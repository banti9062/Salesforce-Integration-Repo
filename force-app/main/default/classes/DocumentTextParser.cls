/**
 * DocumentTextParser  (entry point of the backend parsing)
 * ==================
 *
 * THE WHOLE PROCESS, STEP BY STEP
 * -------------------------------
 *  In the browser (LWC "documentOcrExtractor" + hidden Visualforce page "DocumentOcrEngine"):
 *   1. User picks the Document Type (Aadhaar Card / PAN Card / Resume).
 *   2. User picks a file. The LWC checks the extension and the 4 MB limit BEFORE anything runs.
 *   3. The LWC hands the file bytes to the hidden Visualforce page (inside an iframe) with
 *      window.postMessage. The file never leaves the user's computer.
 *      (Why a Visualforce page? Tesseract.js and PDF.js need Web Workers and WebAssembly,
 *       which Lightning's security layer blocks inside an LWC. A VF page runs on its own
 *       domain and is allowed to use them.)
 *   4. The VF page turns the file into plain TEXT:
 *        - PDF  -> PDF.js reads the built-in text layer (digital PDFs such as e-Aadhaar or
 *                  a resume exported from Word: exact text, no OCR guessing).
 *                  Pages without a text layer (scanned PDFs) are drawn to a canvas and
 *                  sent to Tesseract OCR. Password-protected PDFs ask the user for the password.
 *        - JPG/PNG -> image is enlarged + converted to grayscale, then Tesseract.js OCR
 *                  (LSTM neural-network engine, English model) reads it.
 *        - DOCX -> mammoth.js unzips the Word file and returns its text and links.
 *   5. The VF page posts the text back to the LWC, which calls Apex:
 *        DocumentOcrController.parseDocumentText(documentType, text, method, confidence)
 *
 *  In Apex (this class and the three parsers):
 *   6. Validate input (known document type, text not empty, size cap).
 *   7. Normalize the text (OcrTextUtils.normalize): unify line breaks, fancy quotes, spaces.
 *   8. Send the text to the parser for the selected type:
 *        AadhaarTextParser / PanTextParser / ResumeTextParser
 *      Each parser finds every field with labels ("DOB", "Father's Name"...), fixed
 *      patterns (12-digit Aadhaar, ABCDE1234F PAN, 6-digit pincode, email...) and
 *      position rules ("the name is the line just above the DOB line").
 *      A value that cannot be found is null: nothing is ever made up.
 *   9. Check the result: number checksums (Aadhaar Verhoeff), PAN format, "is this really
 *      the selected document?" and "was anything readable at all?".
 *  10. Build the JSON in the fixed schema order and return it with warnings to the LWC.
 *
 *  Back in the browser:
 *  11. The LWC shows the JSON preview + warnings. User clicks "Save to Record"
 *      (or auto-save is on) -> DocumentOcrController.saveToRecord writes the JSON into the
 *      Long Text Area field (default Extracted_Document_JSON__c) in USER mode, so the
 *      user's own field and record permissions are respected.
 */
public with sharing class DocumentTextParser {
    public static final String AADHAAR = 'Aadhaar Card';
    public static final String PAN = 'PAN Card';
    public static final String RESUME = 'Resume';
    public static final List<String> TYPES = new List<String>{ AADHAAR, PAN, RESUME };

    /** OCR text of a resume is ~5-30k chars; this keeps regex/CPU time safe. */
    public static final Integer MAX_TEXT_CHARS = 100000;
    /** Below this Tesseract confidence (0-100) we warn the user to double-check. */
    public static final Decimal LOW_CONFIDENCE = 70;

    /** What one parser produces. */
    public class Parsed {
        public OcrTextUtils.JsonObj data = new OcrTextUtils.JsonObj();
        public List<String> warnings = new List<String>();
        public String errorCode; // UNREADABLE, WRONG_DOCUMENT
        public String errorMessage;
        public Integer fieldsFound = 0;
        public Integer fieldsTotal = 0;
    }

    public class ParseResult {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String errorCode;
        @AuraEnabled public String message;
        @AuraEnabled public String json;
        @AuraEnabled public List<String> warnings = new List<String>();
        @AuraEnabled public Integer fieldsFound = 0;
        @AuraEnabled public Integer fieldsTotal = 0;
    }

    /**
     * A PDF gives two versions of its text (see ocrEngine.js): visual order and stored
     * order. Parse both and keep the result with more fields found (then more content).
     */
    public static ParseResult parseBest(String documentType, String rawText, String altText, String method, Decimal confidence) {
        ParseResult primary = parse(documentType, rawText, method, confidence);
        if (String.isBlank(altText) || altText == rawText) {
            return primary;
        }
        ParseResult alternative = parse(documentType, altText, method, confidence);
        return score(alternative) > score(primary) ? alternative : primary;
    }

    private static Long score(ParseResult r) {
        if (r == null || !r.success) {
            return -1;
        }
        return r.fieldsFound * 1000000L + (r.json == null ? 0 : r.json.length());
    }

    public static ParseResult parse(String documentType, String rawText, String method, Decimal confidence) {
        ParseResult result = new ParseResult();

        // Step 6: validate input.
        if (!TYPES.contains(documentType)) {
            result.errorCode = 'INVALID_TYPE';
            result.message = 'Choose Aadhaar Card, PAN Card or Resume.';
            return result;
        }
        if (String.isBlank(rawText) || rawText.trim().length() < 15) {
            result.errorCode = 'UNREADABLE';
            result.message = 'No readable text was found in the file. Upload a clearer, well-lit, straight scan.';
            return result;
        }
        if (rawText.length() > MAX_TEXT_CHARS) {
            rawText = rawText.left(MAX_TEXT_CHARS);
        }

        // Step 7: normalize.
        String text = OcrTextUtils.normalize(rawText);

        // Step 8: type-specific parser.
        Parsed parsed;
        if (documentType == AADHAAR) {
            parsed = AadhaarTextParser.parse(text);
        } else if (documentType == PAN) {
            parsed = PanTextParser.parse(text);
        } else {
            parsed = ResumeTextParser.parse(text);
        }

        // Step 9: overall checks.
        if (parsed.errorCode != null) {
            result.errorCode = parsed.errorCode;
            result.message = parsed.errorMessage;
            return result;
        }
        if (method == 'ocr' && confidence != null && confidence < LOW_CONFIDENCE) {
            parsed.warnings.add(
                'OCR confidence is ' + confidence.setScale(0) + '%. The scan is not very clear: please check every value before saving.'
            );
        }

        // Step 10: fixed-order JSON (documentType always first).
        OcrTextUtils.JsonObj out = new OcrTextUtils.JsonObj();
        out.put('documentType', documentType);
        for (String key : parsed.data.keys) {
            out.put(key, parsed.data.get(key));
        }
        result.success = true;
        result.json = OcrTextUtils.toJson(out);
        result.warnings = parsed.warnings;
        result.fieldsFound = parsed.fieldsFound;
        result.fieldsTotal = parsed.fieldsTotal;
        if (parsed.fieldsFound < parsed.fieldsTotal) {
            result.message = parsed.fieldsFound + ' of ' + parsed.fieldsTotal + ' main fields found. Missing fields are null.';
        } else {
            result.message = 'All main fields found.';
        }
        return result;
    }

    /** Count a field as found when it is not null / not an empty list. */
    public static void count(Parsed p, Object value) {
        p.fieldsTotal++;
        if (value == null) {
            return;
        }
        if (value instanceof List<Object> && ((List<Object>) value).isEmpty()) {
            return;
        }
        p.fieldsFound++;
    }
}
