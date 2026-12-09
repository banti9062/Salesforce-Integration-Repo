/*
 * Document OCR engine (runs inside the hidden Visualforce page DocumentOcrEngine)
 * ===========================================================================
 * Why here and not in the LWC?
 *   Tesseract.js (OCR) and PDF.js need Web Workers + WebAssembly. Lightning's security
 *   layer does not allow those inside an LWC. A Visualforce page runs on its own domain
 *   (*.vf.force.com), where they work. The LWC embeds this page in an invisible iframe
 *   and talks to it with window.postMessage.
 *
 * Message protocol
 *   engine -> LWC : { source:'docOcrEngine', channel, type:'ready' }
 *   LWC -> engine : { source:'docOcrLwc', channel, type:'extract', requestId, fileName,
 *                     ext, base64 (file as Base64 text), password? }
 *   engine -> LWC : { type:'progress', requestId, message, pct }
 *                   { type:'result',   requestId, text, method, confidence, pages }
 *                   { type:'error',    requestId, code, message }
 *   "channel" is a random id the LWC puts in the iframe URL; both sides ignore messages
 *   without it. The engine only accepts messages from Salesforce origins.
 *
 * Steps for one file
 *   PDF  : 1. PDF.js opens it (asks for a password if protected, e.g. e-Aadhaar).
 *          2. For each page (max 5) read the text layer. A digital PDF has one, so the
 *             text is exact and no OCR is needed.
 *          3. A page with (almost) no text is a scan: draw it on a canvas at ~180 DPI and
 *             OCR it with Tesseract.
 *   Image: 1. Decode, enlarge small photos (OCR likes ~2000 px), convert to grayscale.
 *          2. Tesseract OCR (LSTM neural network, English model).
 *          3. If confidence is very low, try the image rotated 90 / 270 degrees and keep
 *             the best result (photos taken sideways).
 *   DOCX : mammoth.js unzips the Word file -> HTML -> plain text (+ link URLs).
 *   The text goes back to the LWC, which sends it to Apex to be parsed into JSON.
 *   The file itself is never uploaded anywhere.
 */
(function () {
    'use strict';

    var cfgEl = document.getElementById('ocr-config');
    var CFG = {
        tessWorker: abs(cfgEl.dataset.tessWorker),
        tessCore: abs(cfgEl.dataset.tessCore),
        tessLang: abs(cfgEl.dataset.tessLang).replace(/\/$/, ''),
        pdfLib: abs(cfgEl.dataset.pdfLib),
        pdfWorker: abs(cfgEl.dataset.pdfWorker)
    };
    var PDF_BASE = CFG.pdfLib.replace(/pdf\.min\.js(\?.*)?$/, '');
    var MAX_PDF_PAGES = 5;
    var MIN_TEXT_CHARS_PER_PAGE = 30;
    var MAX_TEXT_CHARS = 100000;

    var channel = new URLSearchParams(window.location.search).get('channel') || '';
    var parentOrigin = null;
    var tessWorkerPromise = null;
    var pdfjsPromise = null;
    var currentRequest = null;

    function abs(u) {
        return new URL(u, window.location.href).href;
    }

    function allowedOrigin(origin) {
        try {
            var host = new URL(origin).hostname;
            return /(\.force\.com|\.salesforce\.com|\.salesforce-setup\.com|\.site\.com)$/.test(host) && origin.indexOf('https://') === 0;
        } catch (e) {
            return false;
        }
    }

    function post(msg) {
        msg.source = 'docOcrEngine';
        msg.channel = channel;
        window.parent.postMessage(msg, parentOrigin || '*');
    }

    function progress(message, pct) {
        post({ type: 'progress', requestId: currentRequest, message: message, pct: pct });
    }

    // ------------------------------------------------------------------ Tesseract
    function getTesseract() {
        if (!tessWorkerPromise) {
            progress('Loading OCR engine (first time only)...', 5);
            tessWorkerPromise = Tesseract.createWorker('eng', 1 /* OEM.LSTM_ONLY */, {
                workerPath: CFG.tessWorker,
                corePath: CFG.tessCore,
                langPath: CFG.tessLang,
                workerBlobURL: false,
                gzip: true,
                logger: function (m) {
                    if (m && m.status === 'recognizing text') {
                        progress('Reading text (OCR)... ' + Math.round((m.progress || 0) * 100) + '%', 30 + Math.round((m.progress || 0) * 60));
                    }
                }
            }).then(function (worker) {
                return worker
                    .setParameters({ preserve_interword_spaces: '1', user_defined_dpi: '300' })
                    .then(function () {
                        return worker;
                    });
            });
            tessWorkerPromise.catch(function () {
                tessWorkerPromise = null; // allow a retry
            });
        }
        return tessWorkerPromise;
    }

    function ocrCanvas(canvas) {
        return getTesseract().then(function (worker) {
            return worker.recognize(canvas, { rotateAuto: true }).then(function (res) {
                return { text: res.data.text || '', confidence: res.data.confidence || 0 };
            });
        });
    }

    // ------------------------------------------------------------------ images
    function prepareImage(bitmap, rotateDeg) {
        var w = bitmap.width;
        var h = bitmap.height;
        var longSide = Math.max(w, h);
        // OCR works best when text is ~25-35 px high: aim for ~2000-2400 px on the long side.
        var scale = longSide < 1600 ? Math.min(2400 / longSide, 3) : longSide > 3500 ? 3000 / longSide : 1;
        var sw = Math.round(w * scale);
        var sh = Math.round(h * scale);
        var swap = rotateDeg === 90 || rotateDeg === 270;
        var canvas = document.createElement('canvas');
        canvas.width = swap ? sh : sw;
        canvas.height = swap ? sw : sh;
        var ctx = canvas.getContext('2d', { willReadFrequently: true });
        ctx.fillStyle = '#fff';
        ctx.fillRect(0, 0, canvas.width, canvas.height);
        ctx.translate(canvas.width / 2, canvas.height / 2);
        ctx.rotate((rotateDeg * Math.PI) / 180);
        ctx.drawImage(bitmap, -sw / 2, -sh / 2, sw, sh);
        // Grayscale (luminance). Tesseract binarizes on its own afterwards.
        var img = ctx.getImageData(0, 0, canvas.width, canvas.height);
        var d = img.data;
        for (var i = 0; i < d.length; i += 4) {
            var y = 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2];
            d[i] = d[i + 1] = d[i + 2] = y;
        }
        ctx.setTransform(1, 0, 0, 1, 0, 0);
        ctx.putImageData(img, 0, 0);
        return canvas;
    }

    function extractImage(buffer, mime) {
        progress('Preparing image...', 10);
        return createImageBitmap(new Blob([buffer], { type: mime })).then(function (bitmap) {
            return ocrCanvas(prepareImage(bitmap, 0)).then(function (best) {
                if (best.confidence >= 55 && best.text.replace(/\s/g, '').length > 40) {
                    return best;
                }
                // Probably a sideways photo: try both rotations, keep the most confident.
                progress('Text unclear, trying rotated image...', 50);
                return ocrCanvas(prepareImage(bitmap, 90)).then(function (r90) {
                    if (r90.confidence > best.confidence) best = r90;
                    return ocrCanvas(prepareImage(bitmap, 270));
                }).then(function (r270) {
                    if (r270.confidence > best.confidence) best = r270;
                    return best;
                });
            });
        }).then(function (r) {
            return { text: r.text, method: 'ocr', confidence: Math.round(r.confidence), pages: 1 };
        });
    }

    // ------------------------------------------------------------------ PDF
    function getPdfJs() {
        if (!pdfjsPromise) {
            pdfjsPromise = import(CFG.pdfLib).then(function (lib) {
                lib.GlobalWorkerOptions.workerSrc = CFG.pdfWorker;
                return lib;
            });
        }
        return pdfjsPromise;
    }

    /*
     * A PDF stores text pieces in "content order", which is NOT always reading order.
     * Canva, for example, writes all headings first and their content later. So for every
     * page we build two versions and let Apex keep the one that gives more fields:
     *   visual  : pieces sorted by position (top to bottom, left to right) and joined into
     *             lines by their y coordinate - correct for single-column layouts.
     *   content : pieces in stored order - often better for two-column layouts.
     * Link targets (clickable URLs) are appended to both, because the visible link text
     * is sometimes shortened.
     */
    function pageText(page) {
        return Promise.all([page.getTextContent(), page.getAnnotations().catch(function () { return []; })]).then(function (res) {
            var tc = res[0];
            var content = '';
            var pieces = [];
            tc.items.forEach(function (item) {
                if (typeof item.str !== 'string') return;
                content += item.str;
                content += item.hasEOL ? '\n' : item.str ? ' ' : '';
                if (item.str.trim() !== '' && item.transform) {
                    pieces.push({
                        s: item.str,
                        x: item.transform[4],
                        y: item.transform[5],
                        w: item.width || 0,
                        h: Math.abs(item.transform[3]) || item.height || 10
                    });
                }
            });
            var visual = visualText(pieces);
            var links = [];
            (res[1] || []).forEach(function (a) {
                if (a && a.url && links.indexOf(a.url) < 0) links.push(a.url);
            });
            var linkText = links.length ? '\n\nHyperlinks in the document:\n' + links.join('\n') : '';
            return {
                visual: visual + linkText,
                content: content.replace(/[ \t]+\n/g, '\n') + linkText
            };
        });
    }

    function visualText(pieces) {
        pieces.sort(function (a, b) {
            return b.y - a.y || a.x - b.x;
        });
        var lines = [];
        pieces.forEach(function (p) {
            var line = null;
            for (var i = 0; i < lines.length; i++) {
                if (Math.abs(lines[i].y - p.y) < Math.max(2, 0.45 * Math.min(lines[i].h, p.h))) {
                    line = lines[i];
                    break;
                }
            }
            if (line) line.items.push(p);
            else lines.push({ y: p.y, h: p.h, items: [p] });
        });
        lines.sort(function (a, b) {
            return b.y - a.y;
        });
        return lines
            .map(function (l) {
                l.items.sort(function (a, b) {
                    return a.x - b.x;
                });
                var s = '';
                var end = null;
                l.items.forEach(function (it) {
                    if (end !== null) {
                        var gap = it.x - end;
                        // big gap = separate column/block, small gap = word space, none = same word
                        s += gap > it.h * 2 ? '   ' : gap > it.h * 0.12 ? ' ' : '';
                    }
                    s += it.s;
                    end = it.x + it.w;
                });
                return s.replace(/\s+$/, '');
            })
            .join('\n');
    }

    function extractPdf(buffer, password) {
        progress('Opening PDF...', 10);
        return getPdfJs().then(function (pdfjsLib) {
            var task = pdfjsLib.getDocument({
                data: new Uint8Array(buffer),
                password: password || undefined,
                cMapUrl: PDF_BASE + 'cmaps/',
                cMapPacked: true,
                standardFontDataUrl: PDF_BASE + 'standard_fonts/',
                wasmUrl: PDF_BASE + 'wasm/',
                isEvalSupported: false,
                enableXfa: false
            });
            return task.promise.catch(function (err) {
                if (err && err.name === 'PasswordException') {
                    var e = new Error(err.code === 2 ? 'Wrong PDF password. Try again.' : 'This PDF is password protected.');
                    e.code = err.code === 2 ? 'PASSWORD_INCORRECT' : 'PASSWORD_REQUIRED';
                    throw e;
                }
                throw err;
            });
        }).then(function (pdf) {
            var count = Math.min(pdf.numPages, MAX_PDF_PAGES);
            var texts = [];
            var altTexts = [];
            var confidences = [];
            var usedOcr = false;
            var chain = Promise.resolve();
            for (var n = 1; n <= count; n++) {
                (function (pageNo) {
                    chain = chain.then(function () {
                        progress('Reading page ' + pageNo + ' of ' + count + '...', 15 + Math.round((pageNo - 1) * (70 / count)));
                        return pdf.getPage(pageNo).then(function (page) {
                            return pageText(page).then(function (pt) {
                                if (pt.visual.replace(/\s/g, '').length >= MIN_TEXT_CHARS_PER_PAGE) {
                                    texts.push(pt.visual);
                                    altTexts.push(pt.content);
                                    return;
                                }
                                // Scanned page: render and OCR.
                                usedOcr = true;
                                var viewport = page.getViewport({ scale: 2.5 });
                                var canvas = document.createElement('canvas');
                                canvas.width = Math.floor(viewport.width);
                                canvas.height = Math.floor(viewport.height);
                                var ctx = canvas.getContext('2d', { willReadFrequently: true });
                                return page.render({ canvasContext: ctx, canvas: canvas, viewport: viewport }).promise.then(function () {
                                    return ocrCanvas(canvas);
                                }).then(function (r) {
                                    texts.push(r.text);
                                    altTexts.push(r.text);
                                    confidences.push(r.confidence);
                                });
                            });
                        });
                    });
                })(n);
            }
            return chain.then(function () {
                var avg = confidences.length ? confidences.reduce(function (a, b) { return a + b; }, 0) / confidences.length : null;
                // Free memory (PDF.js v6 keeps destroy() on the loading task).
                try {
                    if (typeof pdf.destroy === 'function') pdf.destroy();
                    else if (pdf.loadingTask) pdf.loadingTask.destroy();
                } catch (ignore) {
                    /* cleanup only */
                }
                return {
                    text: texts.join('\n\n'),
                    altText: altTexts.join('\n\n'),
                    method: usedOcr ? 'ocr' : 'pdf-text',
                    confidence: avg === null ? null : Math.round(avg),
                    pages: count
                };
            });
        });
    }

    // ------------------------------------------------------------------ DOCX
    function extractDocx(buffer) {
        progress('Reading Word document...', 20);
        return mammoth.convertToHtml({ arrayBuffer: buffer }).then(function (res) {
            var html = res.value || '';
            var doc = new DOMParser().parseFromString('<div>' + html + '</div>', 'text/html');
            var links = [];
            doc.querySelectorAll('a[href]').forEach(function (a) {
                var href = a.getAttribute('href');
                if (/^(https?:|mailto:)/i.test(href) && links.indexOf(href) < 0) links.push(href);
            });
            var flat = html
                .replace(/<li>/g, '<li>• ')
                .replace(/<\/(p|h[1-6]|li|tr)>/g, '\n')
                .replace(/<br\s*\/?>/g, '\n')
                .replace(/<\/td>/g, ' | ');
            var text = new DOMParser().parseFromString('<div>' + flat + '</div>', 'text/html').body.textContent || '';
            if (links.length) text += '\n\nHyperlinks in the document:\n' + links.join('\n');
            return { text: text, method: 'docx', confidence: null, pages: null };
        });
    }

    function base64ToBuffer(b64) {
        var bin = atob(b64);
        var bytes = new Uint8Array(bin.length);
        for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
        return bytes.buffer;
    }

    // ------------------------------------------------------------------ dispatcher
    function handleExtract(msg) {
        currentRequest = msg.requestId;
        var ext = String(msg.ext || '').toLowerCase();
        var job;
        // The LWC sends the file as a Base64 string (safe through Lightning Web Security);
        // an ArrayBuffer is still accepted for direct testing.
        var buffer = typeof msg.base64 === 'string' ? base64ToBuffer(msg.base64) : msg.buffer;
        if (ext === 'pdf') job = extractPdf(buffer, msg.password);
        else if (ext === 'jpg' || ext === 'jpeg') job = extractImage(buffer, 'image/jpeg');
        else if (ext === 'png') job = extractImage(buffer, 'image/png');
        else if (ext === 'docx') job = extractDocx(buffer);
        else job = Promise.reject(Object.assign(new Error('Unsupported file type: .' + ext), { code: 'UNSUPPORTED' }));

        job.then(function (r) {
            var text = (r.text || '').slice(0, MAX_TEXT_CHARS);
            progress('Text extracted.', 95);
            var altText = r.altText && r.altText !== r.text ? r.altText.slice(0, MAX_TEXT_CHARS) : null;
            post({ type: 'result', requestId: msg.requestId, text: text, altText: altText, method: r.method, confidence: r.confidence, pages: r.pages });
        }).catch(function (err) {
            console.error('[DocumentOcrEngine]', err);
            post({
                type: 'error',
                requestId: msg.requestId,
                code: (err && err.code) || 'OCR_FAILED',
                message: (err && err.message) || 'The file could not be read.'
            });
        });
    }

    window.addEventListener('message', function (event) {
        var msg = event.data;
        if (!msg || msg.source !== 'docOcrLwc' || msg.channel !== channel || !allowedOrigin(event.origin)) {
            return;
        }
        parentOrigin = event.origin;
        if (msg.type === 'extract') {
            handleExtract(msg);
        } else if (msg.type === 'ping') {
            post({ type: 'ready' });
        }
    });

    post({ type: 'ready' });
})();
