/**
 * PanTextParser
 * -------------
 * Turns the text of a PAN card (old layout, new layout with labels, or e-PAN PDF)
 * into the PAN JSON:
 *   fullName, fatherName, dob, panNumber, panHolderType, otherDetails
 *
 * HOW EACH FIELD IS FOUND
 *  1. panNumber : a PAN is always 5 letters + 4 digits + 1 letter (ABCDE1234F).
 *                 Every 10-character word is tested. Because we know which position must
 *                 be a letter and which a digit, OCR mix-ups are repaired position by
 *                 position (0<->O, 1<->I, 5<->S, 8<->B). The 4th letter must be a valid
 *                 holder-type letter (P, C, H, F, A, T, B, L, J, G).
 *  2. panHolderType : computed from that 4th letter (P = Individual, C = Company...).
 *                 Pure rule, never guessed.
 *  3. dob       : first date on the card (DD/MM/YYYY).
 *  4. fatherName: the line after the "Father's Name" label.
 *  5. fullName  : the line after the "Name" label.
 *     Old cards have no labels: after the "INCOME TAX DEPARTMENT / GOVT. OF INDIA" header
 *     the first name line is the holder and the second is the father.
 *  6. otherDetails: e-PAN marker, "Date of issue" if printed.
 *  7. checks    : nothing found -> UNREADABLE; Aadhaar text and no PAN -> WRONG_DOCUMENT.
 */
public with sharing class PanTextParser {
    public static final Map<String, String> HOLDER_TYPES = new Map<String, String>{
        'P' => 'Individual',
        'C' => 'Company',
        'H' => 'Hindu Undivided Family (HUF)',
        'F' => 'Firm / LLP',
        'A' => 'Association of Persons (AOP)',
        'T' => 'Trust',
        'B' => 'Body of Individuals (BOI)',
        'L' => 'Local Authority',
        'J' => 'Artificial Juridical Person',
        'G' => 'Government'
    };

    public static DocumentTextParser.Parsed parse(String text) {
        DocumentTextParser.Parsed p = new DocumentTextParser.Parsed();
        OcrTextUtils.JsonObj other = new OcrTextUtils.JsonObj();
        List<String> ls = OcrTextUtils.lines(text);

        // 1 + 2. PAN number and holder type
        String pan = findPan(text);
        String holderType = pan == null ? null : HOLDER_TYPES.get(pan.substring(3, 4));

        // 3. DOB: the first date that is not an issue date
        String dob = OcrTextUtils.normalizeDate(
            OcrTextUtils.firstGroup(text, '(?i)(?:Date\\s*of\\s*Birth|DOB|Birth)[^0-9]{0,25}([0-9]{1,2}\\s*[/\\-.]\\s*[0-9]{1,2}\\s*[/\\-.]\\s*[0-9]{4})', 1)
        );
        if (dob == null) {
            for (String line : ls) {
                if (Pattern.compile('(?i)issue').matcher(line).find()) {
                    continue;
                }
                dob = OcrTextUtils.normalizeDate(line);
                if (dob != null) {
                    break;
                }
            }
        }

        // 4 + 5. Labelled layout
        String fatherName = null;
        String fullName = null;
        for (Integer i = 0; i < ls.size(); i++) {
            String line = ls[i];
            Boolean fatherLabel = Pattern.compile('(?i)father').matcher(line).find();
            Boolean nameLabel = !fatherLabel && Pattern.compile('(?i)(^|/|\\s)name\\s*[:\\-]?\\s*(.*)$').matcher(line).find();
            if (fatherLabel && fatherName == null) {
                fatherName = valueAfterLabel(ls, i, '(?i).*father\'?s?\\s*name\\s*[:\\-]?\\s*(.*)$');
            } else if (nameLabel && fullName == null) {
                fullName = valueAfterLabel(ls, i, '(?i).*name\\s*[:\\-]?\\s*(.*)$');
            }
        }

        // 5b. Old layout (no labels)
        if (fullName == null) {
            Integer headerIdx = -1;
            for (Integer i = 0; i < ls.size(); i++) {
                if (Pattern.compile('(?i)(govt|government|india|income\\s*tax)').matcher(ls[i]).find()) {
                    headerIdx = i;
                }
                if (OcrTextUtils.normalizeDate(ls[i]) != null) {
                    break; // header lines come before the DOB
                }
            }
            List<String> names = new List<String>();
            for (Integer i = headerIdx + 1; i < ls.size() && names.size() < 2; i++) {
                if (OcrTextUtils.normalizeDate(ls[i]) != null) {
                    break;
                }
                if (!OcrTextUtils.hasNonAscii(ls[i]) && OcrTextUtils.isNameLine(ls[i])) {
                    names.add(ls[i]);
                }
            }
            if (names.size() >= 1) {
                fullName = names[0];
            }
            if (names.size() == 2 && fatherName == null) {
                fatherName = names[1];
            }
        }

        // 6. Other details
        if (Pattern.compile('(?i)\\be-?\\s?PAN\\b').matcher(text).find()) {
            other.put('Card Type', 'e-PAN');
        }
        String issued = OcrTextUtils.normalizeDate(OcrTextUtils.firstGroup(text, '(?i)(?:Date\\s*of\\s*Issue|Issue\\s*Date|Issued\\s*on)[^0-9]{0,10}([0-9/\\-. ]{8,12})', 1));
        if (issued != null) {
            other.put('Issue Date', issued);
        }

        // 7. Checks
        Boolean looksAadhaar = Pattern.compile('(?i)aadhaar|aadhar|unique\\s*identification|uidai').matcher(text).find();
        if (pan == null && looksAadhaar) {
            p.errorCode = 'WRONG_DOCUMENT';
            p.errorMessage = 'This looks like an Aadhaar Card, not a PAN Card. Change the Document Type or upload the PAN.';
            return p;
        }
        if (pan == null && fullName == null && dob == null) {
            p.errorCode = 'UNREADABLE';
            p.errorMessage = 'Could not read PAN details. Upload a clearer, straight, well-lit scan.';
            return p;
        }
        if (pan == null) {
            p.warnings.add('PAN number not found or not in the ABCDE1234F format. Retake the photo straight and sharp.');
        }
        if (holderType != null && holderType != 'Individual') {
            fatherName = null; // company / firm cards have no father's name
        }

        p.data.put('fullName', fullName);
        p.data.put('fatherName', fatherName);
        p.data.put('dob', dob);
        p.data.put('panNumber', pan);
        p.data.put('panHolderType', holderType);
        p.data.put('otherDetails', other);
        for (String k : new List<String>{ 'fullName', 'fatherName', 'dob', 'panNumber' }) {
            DocumentTextParser.count(p, p.data.get(k));
        }
        return p;
    }

    /** Step 1 in detail. */
    @TestVisible
    private static String findPan(String text) {
        String upper = text.toUpperCase();
        // Exact match first.
        Matcher exact = Pattern.compile('(?<![A-Z0-9])([A-Z]{3}[PCHFATBLJG][A-Z][0-9]{4}[A-Z])(?![A-Z0-9])').matcher(upper);
        if (exact.find()) {
            return exact.group(1);
        }
        // Repair OCR mix-ups position by position.
        Matcher m = Pattern.compile('(?<![A-Z0-9])([A-Z0-9]{5}\\s?[A-Z0-9]{4}\\s?[A-Z0-9])(?![A-Z0-9])').matcher(upper);
        while (m.find()) {
            String token = m.group(1).replaceAll('\\s', '');
            if (token.length() != 10) {
                continue;
            }
            String fixed = OcrTextUtils.fixLetters(token.substring(0, 5)) +
                OcrTextUtils.fixDigits(token.substring(5, 9)) +
                OcrTextUtils.fixLetters(token.substring(9, 10));
            if (Pattern.matches('[A-Z]{3}[PCHFATBLJG][A-Z][0-9]{4}[A-Z]', fixed)) {
                return fixed;
            }
        }
        return null;
    }

    /** Value written on the same line after the label, else the next name-looking line. */
    private static String valueAfterLabel(List<String> ls, Integer idx, String regex) {
        Matcher m = Pattern.compile(regex).matcher(ls[idx]);
        if (m.matches()) {
            String same = OcrTextUtils.asciiOnly(m.group(1));
            if (OcrTextUtils.isNameLine(same)) {
                return same;
            }
        }
        for (Integer i = idx + 1; i < ls.size() && i <= idx + 2; i++) {
            String candidate = OcrTextUtils.asciiOnly(ls[i]);
            if (OcrTextUtils.isNameLine(candidate)) {
                return candidate;
            }
        }
        return null;
    }
}
