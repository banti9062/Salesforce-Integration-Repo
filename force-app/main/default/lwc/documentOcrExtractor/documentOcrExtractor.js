/**
 * documentOcrExtractor
 * --------------------
 * Upload an Aadhaar Card, PAN Card or Resume -> free in-browser OCR -> structured JSON
 * -> saved into a Long Text Area field of the current record.
 *
 * Flow (see DocumentTextParser.cls for the full step list):
 *  1. User selects the Document Type (required). Until then the file input is disabled.
 *  2. User selects a file. We check extension, real file signature and the 4 MB limit here,
 *     before any processing.
 *  3. The file bytes are posted to the hidden Visualforce page (iframe) "DocumentOcrEngine",
 *     which runs PDF.js / Tesseract.js / mammoth.js and posts back plain text.
 *  4. The text (PDF: in visual AND stored order) goes to Apex DocumentOcrController.parseDocumentTextBest -> JSON + warnings.
 *  5. Preview (editable). "Save to Record" -> DocumentOcrController.saveToRecord.
 */
import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import parseDocumentTextBest from '@salesforce/apex/DocumentOcrController.parseDocumentTextBest';
import saveToRecord from '@salesforce/apex/DocumentOcrController.saveToRecord';

const MAX_BYTES = 4 * 1024 * 1024;
const ENGINE_TIMEOUT_MS = 20000;
const EXTRACT_TIMEOUT_MS = 180000;

const TYPES = {
    'Aadhaar Card': ['pdf', 'jpg', 'jpeg', 'png'],
    'PAN Card': ['pdf', 'jpg', 'jpeg', 'png'],
    Resume: ['pdf', 'docx', 'jpg', 'jpeg', 'png']
};

const METHOD_LABELS = {
    'pdf-text': 'PDF text layer (exact, no OCR needed)',
    ocr: 'OCR (Tesseract.js)',
    docx: 'Word document text'
};

export default class DocumentOcrExtractor extends LightningElement {
    @api recordId;
    @api objectApiName;
    @api targetFieldApiName = 'Extracted_Document_JSON__c';
    @api autoSave = false;
    @api cardTitle = 'Document OCR';

    documentType;
    fileName;
    busy = false;
    progressMessage = '';
    progressPct = 0;
    errorMessage;
    canRetry = false;
    needPassword = false;
    pdfPassword = '';
    jsonText;
    warnings = [];
    resultInfo;
    rawText;
    showRawText = false;
    saved = false;

    channel = Math.random().toString(36).slice(2) + Date.now().toString(36);
    engineOrigin;
    engineReady = false;
    pendingRequest; // { requestId, ext, buffer }
    lastFile; // { name, ext, buffer } for retry / password
    requestSeq = 0;
    timeoutId;
    messageHandler;

    // ------------------------------------------------------------------ getters
    get typeOptions() {
        return Object.keys(TYPES).map((t) => ({ label: t, value: t }));
    }
    get allowedExt() {
        return this.documentType ? TYPES[this.documentType] : [];
    }
    get acceptAttr() {
        return this.allowedExt.map((e) => '.' + e).join(',');
    }
    get fileDisabled() {
        return !this.documentType || this.busy;
    }
    get fileHelp() {
        if (!this.documentType) {
            return 'Select a Document Type first.';
        }
        return 'Allowed: ' + this.allowedExt.map((e) => '.' + e).join(', ') + ' | Max 4 MB';
    }
    get engineUrl() {
        return '/apex/DocumentOcrEngine?channel=' + encodeURIComponent(this.channel);
    }
    get hasResult() {
        return !!this.jsonText && !this.busy;
    }
    get hasWarnings() {
        return this.warnings && this.warnings.length > 0;
    }
    get saveDisabled() {
        return this.busy || !this.jsonText || !this.recordId;
    }
    get saveLabel() {
        return this.saved ? 'Saved' : 'Save to Record';
    }
    get rawTextLabel() {
        return this.showRawText ? 'Hide extracted text' : 'Show extracted text';
    }

    // ------------------------------------------------------------------ lifecycle
    connectedCallback() {
        this.messageHandler = this.handleEngineMessage.bind(this);
        window.addEventListener('message', this.messageHandler);
    }

    disconnectedCallback() {
        window.removeEventListener('message', this.messageHandler);
        clearTimeout(this.timeoutId);
    }

    // ------------------------------------------------------------------ UI handlers
    handleTypeChange(event) {
        this.documentType = event.detail.value;
        this.reset(false);
    }

    async handleFileChange(event) {
        const files = event.detail.files || (event.target && event.target.files);
        const file = files && files[0];
        if (!file) {
            return;
        }
        this.reset(false);
        this.fileName = file.name;

        // Step 2: validate before any processing.
        const ext = (file.name.split('.').pop() || '').toLowerCase();
        if (!this.allowedExt.includes(ext)) {
            this.fail('".' + ext + '" is not allowed for ' + this.documentType + '. Allowed: ' + this.allowedExt.join(', ') + '.');
            return;
        }
        if (file.size > MAX_BYTES) {
            this.fail('The file is ' + (file.size / 1048576).toFixed(1) + ' MB. The limit is 4 MB. Compress it or take a smaller photo.');
            return;
        }
        if (file.size === 0) {
            this.fail('The file is empty.');
            return;
        }
        // Read the file as Base64 TEXT. (Lightning Web Security wraps ArrayBuffers coming from
        // a File, so typed-array views over them read as empty; plain strings pass through safely,
        // both here and in postMessage to the engine iframe.)
        let base64;
        try {
            base64 = await this.readAsBase64(file);
        } catch (e) {
            this.fail('The file could not be read by the browser: ' + this.errorText(e));
            return;
        }
        const head = atob(base64.slice(0, 1368)); // first ~1 KB as a binary string
        if (!this.signatureMatches(ext, head)) {
            this.fail('The file content does not match its extension (.' + ext + '). It may be renamed or corrupted.');
            return;
        }
        this.lastFile = { name: file.name, ext, base64 };
        this.startExtraction();
    }

    handlePasswordChange(event) {
        this.pdfPassword = event.target.value;
    }

    handleUnlock() {
        if (!this.pdfPassword) {
            return;
        }
        this.needPassword = false;
        this.startExtraction(this.pdfPassword);
    }

    handleRetry() {
        if (this.lastFile) {
            this.startExtraction(this.pdfPassword || undefined);
        }
    }

    handleJsonEdit(event) {
        this.jsonText = event.detail ? event.detail.value : event.target.value;
        this.saved = false;
    }

    toggleRawText() {
        this.showRawText = !this.showRawText;
    }

    handleStartOver() {
        this.reset(true);
    }

    async handleCopy() {
        try {
            await navigator.clipboard.writeText(this.jsonText);
            this.toast('Copied', 'JSON copied to the clipboard.', 'success');
        } catch (e) {
            this.toast('Copy failed', 'Select the text and copy it manually.', 'warning');
        }
    }

    async handleSave() {
        let pretty;
        try {
            pretty = JSON.stringify(JSON.parse(this.jsonText), null, 2);
        } catch (e) {
            this.toast('Invalid JSON', 'Fix the JSON before saving: ' + e.message, 'error');
            return;
        }
        this.busy = true;
        this.progressMessage = 'Saving...';
        try {
            const msg = await saveToRecord({
                recordId: this.recordId,
                fieldApiName: this.targetFieldApiName,
                jsonText: pretty
            });
            this.jsonText = pretty;
            this.saved = true;
            this.toast('Saved', msg, 'success');
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        } catch (e) {
            this.toast('Save failed', this.errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }

    // ------------------------------------------------------------------ extraction
    startExtraction(password) {
        this.errorMessage = undefined;
        this.canRetry = false;
        this.jsonText = undefined;
        this.warnings = [];
        this.resultInfo = undefined;
        this.busy = true;
        this.progress('Starting...', 2);

        this.requestSeq += 1;
        this.pendingRequest = {
            requestId: this.channel + '-' + this.requestSeq,
            ext: this.lastFile.ext,
            password
        };
        clearTimeout(this.timeoutId);
        if (this.engineReady) {
            this.sendToEngine();
        } else {
            this.progress('Loading OCR engine...', 3);
            this.pingEngine();
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this.timeoutId = setTimeout(() => {
                if (!this.engineReady && this.busy) {
                    this.fail(
                        'The OCR engine did not load. Ask your admin to give you the "Document OCR User" permission set (Visualforce page DocumentOcrEngine).',
                        true
                    );
                }
            }, ENGINE_TIMEOUT_MS);
        }
    }

    pingEngine() {
        const frame = this.template.querySelector('iframe.engine-frame');
        if (frame && frame.contentWindow && this.engineOrigin) {
            frame.contentWindow.postMessage({ source: 'docOcrLwc', channel: this.channel, type: 'ping' }, this.engineOrigin);
        }
    }

    sendToEngine() {
        const frame = this.template.querySelector('iframe.engine-frame');
        const req = this.pendingRequest;
        if (!frame || !req) {
            return;
        }
        frame.contentWindow.postMessage(
            {
                source: 'docOcrLwc',
                channel: this.channel,
                type: 'extract',
                requestId: req.requestId,
                fileName: this.lastFile.name,
                ext: req.ext,
                base64: this.lastFile.base64,
                password: req.password
            },
            this.engineOrigin
        );
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.timeoutId = setTimeout(() => {
            if (this.busy && this.pendingRequest === req) {
                this.fail('Reading the file took too long. Try a smaller or clearer file.', true);
            }
        }, EXTRACT_TIMEOUT_MS);
    }

    handleEngineMessage(event) {
        const msg = event.data;
        if (!msg || msg.source !== 'docOcrEngine' || msg.channel !== this.channel) {
            return;
        }
        let host = '';
        try {
            host = new URL(event.origin).hostname;
        } catch (e) {
            return;
        }
        if (!/(\.force\.com|\.salesforce\.com|\.visualforce\.com|\.salesforce-setup\.com)$/.test(host)) {
            return;
        }
        if (msg.type === 'ready') {
            this.engineOrigin = event.origin;
            const wasReady = this.engineReady;
            this.engineReady = true;
            if (!wasReady && this.busy && this.pendingRequest) {
                clearTimeout(this.timeoutId);
                this.sendToEngine();
            }
            return;
        }
        if (!this.pendingRequest || msg.requestId !== this.pendingRequest.requestId) {
            return; // stale message from an older request
        }
        if (msg.type === 'progress') {
            this.progress(msg.message, msg.pct);
        } else if (msg.type === 'error') {
            clearTimeout(this.timeoutId);
            this.pendingRequest = undefined;
            if (msg.code === 'PASSWORD_REQUIRED' || msg.code === 'PASSWORD_INCORRECT') {
                this.busy = false;
                this.needPassword = true;
                this.pdfPassword = '';
                this.errorMessage =
                    msg.code === 'PASSWORD_INCORRECT'
                        ? 'Wrong password. Try again.'
                        : 'This PDF is password protected. e-Aadhaar password = first 4 letters of the name in CAPITALS + year of birth (e.g. RAME1990).';
                return;
            }
            this.fail('Could not read the file: ' + msg.message, true);
        } else if (msg.type === 'result') {
            clearTimeout(this.timeoutId);
            this.pendingRequest = undefined;
            this.parseText(msg);
        }
    }

    async parseText(engineResult) {
        this.rawText = engineResult.text;
        this.progress('Finding fields...', 97);
        try {
            const res = await parseDocumentTextBest({
                documentType: this.documentType,
                text: engineResult.text,
                altText: engineResult.altText || null,
                method: engineResult.method,
                confidence: engineResult.confidence
            });
            if (!res.success) {
                this.fail(res.message, res.errorCode === 'UNREADABLE');
                return;
            }
            this.jsonText = res.json;
            this.warnings = (res.warnings || []).map((w, i) => ({ key: 'w' + i, text: w }));
            const parts = [METHOD_LABELS[engineResult.method] || engineResult.method];
            if (engineResult.confidence !== null && engineResult.confidence !== undefined) {
                parts.push('confidence ' + engineResult.confidence + '%');
            }
            parts.push(res.message);
            this.resultInfo = parts.join(' | ');
            this.busy = false;
            this.toast('Extraction complete', res.message, res.warnings && res.warnings.length ? 'warning' : 'success');
            if (this.autoSave) {
                await this.handleSave();
            }
        } catch (e) {
            this.fail(this.errorText(e), true);
        }
    }

    // ------------------------------------------------------------------ helpers
    /** File -> Base64 string (without the "data:...;base64," prefix). */
    readAsBase64(file) {
        return new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => {
                const url = String(reader.result || '');
                resolve(url.substring(url.indexOf(',') + 1));
            };
            reader.onerror = () => reject(reader.error || new Error('read error'));
            reader.readAsDataURL(file);
        });
    }

    /**
     * Magic bytes, checked on a binary string (one char = one byte):
     * PDF "%PDF" (may follow a little junk, allowed in the first 1 KB), PNG 89 50 4E 47,
     * JPEG FF D8 FF, DOCX (zip) "PK".
     */
    signatureMatches(ext, head) {
        const b = (i) => head.charCodeAt(i);
        if (ext === 'pdf') return head.indexOf('%PDF') !== -1 && head.indexOf('%PDF') < 1024;
        if (ext === 'png') return b(0) === 0x89 && b(1) === 0x50 && b(2) === 0x4e && b(3) === 0x47;
        if (ext === 'jpg' || ext === 'jpeg') return b(0) === 0xff && b(1) === 0xd8 && b(2) === 0xff;
        if (ext === 'docx') return b(0) === 0x50 && b(1) === 0x4b;
        return false;
    }

    progress(message, pct) {
        this.progressMessage = message;
        if (typeof pct === 'number') {
            this.progressPct = Math.max(0, Math.min(100, pct));
        }
    }

    fail(message, canRetry = false) {
        clearTimeout(this.timeoutId);
        this.busy = false;
        this.errorMessage = message;
        this.canRetry = canRetry && !!this.lastFile;
        this.toast('Extraction failed', message, 'error');
    }

    reset(clearType) {
        clearTimeout(this.timeoutId);
        if (clearType) {
            this.documentType = undefined;
        }
        this.fileName = undefined;
        this.busy = false;
        this.errorMessage = undefined;
        this.canRetry = false;
        this.needPassword = false;
        this.pdfPassword = '';
        this.jsonText = undefined;
        this.warnings = [];
        this.resultInfo = undefined;
        this.rawText = undefined;
        this.showRawText = false;
        this.saved = false;
        this.pendingRequest = undefined;
        this.lastFile = undefined;
        const input = this.template.querySelector('lightning-input[data-id="file"]');
        if (input) {
            input.value = null;
        }
    }

    errorText(e) {
        if (e && e.body && e.body.message) return e.body.message;
        if (e && e.message) return e.message;
        return 'Unexpected error.';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
