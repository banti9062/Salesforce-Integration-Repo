# Document OCR (Aadhaar / PAN / Resume): How It Works

100% free: no API key, no paid service, no callout. The OCR runs in the user's browser;
the file is never uploaded anywhere. Only the extracted text goes to Apex.

## Components

| Piece | Name | What it does |
| --- | --- | --- |
| LWC | `documentOcrExtractor` | UI: document type, file picker, checks, preview, save |
| Visualforce page | `DocumentOcrEngine` | Hidden iframe that runs the OCR libraries |
| Static resource | `OcrEngine` | Engine script (`ocrEngine.js`): PDF / image / DOCX to text |
| Static resource | `OcrTesseract` | Tesseract.js 7 + WebAssembly core (Apache-2.0) |
| Static resource | `OcrTesseractEng` | English OCR model `eng.traineddata.gz` (best_int) |
| Static resource | `OcrPdfJs` | PDF.js 6.5 + cmaps + fonts + image decoders (Apache-2.0) |
| Static resource | `OcrMammoth` | mammoth.js 1.13 for .docx (BSD-2) |
| Apex | `DocumentOcrController` | `parseDocumentText`, `saveToRecord` |
| Apex | `DocumentTextParser` | Entry point: validate, normalize, pick parser, build JSON |
| Apex | `AadhaarTextParser`, `PanTextParser`, `ResumeTextParser` | Field rules per document |
| Apex | `OcrTextUtils` | Ordered JSON, dates, name check, OCR digit fixes, Verhoeff |
| Test | `DocumentOcrControllerTest` | 10 tests (dummy data) |
| Field | `Contact.Extracted_Document_JSON__c`, `Lead.Extracted_Document_JSON__c` | Long Text Area (131,072) |
| Permission set | `Document_OCR_User` | Apex class + VF page + field access |

## The process, step by step

1. **Choose the Document Type** (required): Aadhaar Card, PAN Card or Resume. The file picker stays disabled until you do.
2. **Choose the file.** The LWC checks it before anything else runs:
   - extension: Aadhaar/PAN `.pdf .jpg .jpeg .png`; Resume also `.docx`
   - size: 4 MB maximum
   - real content: the first bytes must match the extension (PDF `%PDF`, PNG, JPEG, DOCX zip `PK`)
3. **File to the engine.** The LWC reads the file as Base64 text (Lightning Web Security hides raw file bytes from an LWC, but plain text passes through) and posts it to the hidden Visualforce page with `postMessage`. Both sides check a random channel id and that the origin is a Salesforce domain.
   *Why a VF page?* Tesseract.js and PDF.js need Web Workers and WebAssembly, which Lightning's security layer blocks inside an LWC. A VF page runs on its own `*.vf.force.com` domain, where they are allowed.
4. **File to text** (in the browser):
   - **PDF:** PDF.js opens it. Password-protected PDFs (e-Aadhaar) make the LWC ask for the password: first 4 letters of the name in CAPITALS + year of birth. For each page (max 5), PDF.js reads the built-in text layer, which is exact. It builds two versions: **visual order** (pieces sorted by position on the page, top to bottom and left to right) and **stored order** (the order inside the file). They differ for designs like Canva, which stores all headings first. Clickable link targets are added to both. A page without text (a scan) is drawn at ~180 DPI and OCR'd by Tesseract.
   - **JPG/PNG:** the image is resized to ~2000–2400 px, converted to grayscale, then OCR'd by Tesseract (LSTM neural network, English model). If confidence is under 55%, it also tries the image rotated 90° and 270° and keeps the best result.
   - **DOCX:** mammoth.js unzips the Word file into HTML, which becomes plain text plus the link URLs.
5. **Text to Apex:** `DocumentOcrController.parseDocumentTextBest(type, text, altText, method, confidence)`. For PDFs both text versions are parsed, and the result with more fields found is kept.
6. **Validate:** known type; the text is not empty; capped at 100,000 characters.
7. **Normalize:** one line-break style, plain quotes and dashes, single spaces.
8. **Parse with that document's rules** (details are in each class header):
   - **Aadhaar:** VID (16 digits) and Enrolment No are found and removed first. Then the Aadhaar number (12 digits; OCR look-alikes fixed: O→0, I→1, S→5, B→8; Verhoeff checksum preferred), DOB / Year of Birth, gender word, name (the line just above DOB, or after "To" in e-Aadhaar), S/O-D/O-W/O-C/O, the address after "Address:" up to the pincode, and otherDetails (Issue Date, Download Date, Mobile, Enrolment No).
   - **PAN:** the PAN must be `AAAAA9999A` and is repaired position by position. The 4th letter gives `panHolderType` (P = Individual, C = Company…), computed rather than guessed. Name and father's name come from the line after their labels; old cards without labels use header order. DOB is the first date.
   - **Resume:** first, contact details from patterns (email, phone, LinkedIn and other URLs, name in the first lines, "Location:", "N+ years of experience"). Then headings split the text into sections (Summary, Skills, Experience, Education, Certifications, Projects, Languages, Achievements, Hobbies). Each section has its own rule: a job starts at a date range; an education entry starts at a degree word, etc.
9. **Checks:** if nothing is readable the result is `UNREADABLE`. If a PAN is uploaded as Aadhaar (or the other way round), the result is `WRONG_DOCUMENT`. Warnings (no error) cover a failed checksum, a missing address (back side not uploaded), low OCR confidence (< 70%) or no resume sections found.
10. **JSON** is built in a fixed key order, with `documentType` first. A missing value is `null`, and a missing list is `[]`. Nothing is invented.
11. **Preview:** the LWC shows the method, confidence, number of fields found, the warnings, and the JSON in an editable box. "Show extracted text" shows the raw OCR text.
12. **Save to Record** (or turn on auto-save): `saveToRecord` checks that the field exists, is a Long Text Area, is editable by the user, and that the text is valid JSON and fits. It then updates in **USER mode**, so the user's own record and field permissions apply. The record page refreshes.

## Setup (once)

1. Deploy the components above. They are already deployed to `salesforcedc_com74_agentforce_com`.
2. Assign the permission set **Document OCR User** to each user.
3. Open a Contact or Lead and click **⚙ > Edit Page**. Drag **Document OCR (Aadhaar / PAN / Resume)** onto the page, then **Save** and **Activate**.
4. Optional component settings: Card Title, Target Field API Name (any Long Text Area field on that object), and Save automatically.

## Honest limits

- No AI: fields are found by labels, patterns and positions. Clear scans and digital PDFs give very good results. Blurry, dark or angled phone photos give worse OCR: always check the preview.
- English OCR model only. Hindi text is ignored, and the English copy printed on the cards is used.
- Resumes with two columns, tables or graphics can come out in a different text order, and then work or education entries may be split wrongly.
- Only the first 5 pages of a PDF are read.
- The first OCR in a browser loads about 4.5 MB of OCR files. The browser caches them afterwards.
