/**
 * AadhaarTextParser
 * -----------------
 * Turns the text of an Aadhaar card (front + back, PVC card, or e-Aadhaar PDF letter)
 * into the Aadhaar JSON:
 *   fullName, aadhaarNumber, dob, gender, careOf, address, pincode, vid, otherDetails
 *
 * HOW EACH FIELD IS FOUND (in this order, because later steps use earlier results)
 *  1. vid           : "VID : 1234 5678 9012 3456" (16 digits). Removed from the text
 *                     afterwards so it is never mistaken for the Aadhaar number.
 *  2. Enrolment No  : "Enrolment No.: 1234/12345/12345" -> otherDetails, then removed too.
 *  3. aadhaarNumber : 12 digits in groups of 4. Lines full of digits are first cleaned
 *                     of OCR look-alikes (O->0, I->1...). If several candidates exist we
 *                     prefer the one that passes the Verhoeff checksum, then the one seen
 *                     most often (e-Aadhaar prints it 2-3 times). Masked "XXXX XXXX 1234"
 *                     is kept as-is.
 *  4. dob           : after a "DOB / Date of Birth" label; else "Year of Birth: 1990".
 *  5. gender        : the word MALE / FEMALE / TRANSGENDER.
 *  6. fullName      : on the card the name is printed on the line(s) just ABOVE the
 *                     DOB line -> nearest line above that looks like a name.
 *                     On the e-Aadhaar letter it is the line after "To".
 *  7. careOf        : "S/O", "D/O", "W/O", "C/O" + name.
 *  8. address       : text after the "Address:" label up to the line holding the pincode
 *                     (or the "To" block of the e-Aadhaar letter). Hindi lines and the
 *                     care-of part are removed.
 *  9. pincode       : the 6-digit number at the end of the address.
 * 10. otherDetails  : Issue Date, Download Date, Mobile, Enrolment No when printed.
 * 11. checks        : nothing found -> UNREADABLE; looks like a PAN card -> WRONG_DOCUMENT;
 *                     checksum failure -> warning.
 */
public with sharing class AadhaarTextParser {
    private static final String DIGIT4 = '[0-9]{4}';

    public static DocumentTextParser.Parsed parse(String text) {
        DocumentTextParser.Parsed p = new DocumentTextParser.Parsed();
        OcrTextUtils.JsonObj other = new OcrTextUtils.JsonObj();

        // Clean digit-heavy lines (numbers) of OCR look-alike letters.
        List<String> fixedLines = new List<String>();
        for (String line : text.split('\n')) {
            String digits = OcrTextUtils.digitsOnly(line);
            Boolean numberLine = digits.length() >= 8 && line.replaceAll('[^A-Za-z]', '').length() <= 4;
            fixedLines.add(numberLine ? fixNumberTokens(line) : line);
        }
        String work = String.join(fixedLines, '\n');

        // 1. VID
        String vid = null;
        String vidRaw = OcrTextUtils.firstGroup(
            work,
            '(?i)VID\\s*[:\\-]?\\s*([0-9]{4}\\s?[0-9]{4}\\s?[0-9]{4}\\s?[0-9]{4})(?![0-9])',
            1
        );
        if (vidRaw != null) {
            vid = OcrTextUtils.groupsOf4(OcrTextUtils.digitsOnly(vidRaw));
        }
        work = work.replaceAll('(?<![0-9])[0-9]{4} ?[0-9]{4} ?[0-9]{4} ?[0-9]{4}(?![0-9])', ' ');

        // 2. Enrolment number
        String enrol = OcrTextUtils.firstGroup(work, '(?i)Enrol+ment\\s*No\\.?\\s*[:\\-]?\\s*([0-9][0-9/ ]{9,30}[0-9])', 1);
        if (enrol != null) {
            other.put('Enrolment No', enrol.replaceAll('\\s+', ' ').trim());
            work = work.replace(enrol, ' ');
        }

        // 3. Aadhaar number
        String aadhaar = findAadhaarNumber(work, p);

        // 4. DOB / Year of birth
        String dob = OcrTextUtils.normalizeDate(
            OcrTextUtils.firstGroup(work, '(?i)(?:DOB|D\\.O\\.B|Date\\s*of\\s*Birth|Birth)\\s*[:\\-/]?\\s*([0-9]{1,2}\\s*[/\\-.]\\s*[0-9]{1,2}\\s*[/\\-.]\\s*[0-9]{4})', 1)
        );
        if (dob == null) {
            dob = OcrTextUtils.firstGroup(work, '(?i)(?:Year\\s*of\\s*Birth|YOB)\\s*[:\\-]?\\s*((?:19|20)[0-9]{2})', 1);
        }

        // 5. Gender
        String gender = OcrTextUtils.firstGroup(work, '(?i)\\b(female|male|transgender)\\b', 1);
        if (gender != null) {
            gender = gender.substring(0, 1).toUpperCase() + gender.substring(1).toLowerCase();
        }

        List<String> ls = OcrTextUtils.lines(work);

        // 6. Full name
        String fullName = nameAboveDob(ls);
        Integer toIdx = indexOfLine(ls, '(?i)^to[,:]?$');
        if (fullName == null && toIdx >= 0 && toIdx + 1 < ls.size() && OcrTextUtils.isNameLine(ls[toIdx + 1])) {
            fullName = ls[toIdx + 1];
        }

        // 7. Care of
        String careOf = null;
        Matcher co = Pattern.compile('(?i)\\b([SDWC])\\s*/\\s*O\\s*[:,\\-]?\\s*([A-Za-z][A-Za-z .\']{1,60})').matcher(work);
        if (co.find()) {
            careOf = co.group(1).toUpperCase() + '/O: ' + co.group(2).trim();
        }

        // 8 + 9. Address and pincode
        List<String> addressLines = addressBlock(ls, toIdx, fullName);
        String address = null;
        String pincode = null;
        if (!addressLines.isEmpty()) {
            String joined = String.join(addressLines, ', ');
            // remove care-of part ("S/O: Name,")
            joined = joined.replaceAll('(?i)\\b[SDWC]\\s*/\\s*O\\s*[:,\\-]?\\s*[A-Za-z][A-Za-z .\']{1,60}[,]?', '');
            List<String> pins = OcrTextUtils.allMatches(joined, '(?<![0-9])([1-9][0-9]{5})(?![0-9])', 1);
            if (!pins.isEmpty()) {
                pincode = pins[pins.size() - 1];
                joined = joined.replaceAll('[\\s,\\-]*' + pincode + '\\s*$', '');
            }
            joined = joined.replaceAll('\\s*,\\s*', ', ').replaceAll('(, ){2,}', ', ').replaceAll('^[,\\s]+|[,\\s]+$', '');
            address = OcrTextUtils.blankToNull(joined);
        }
        if (pincode == null) {
            List<String> pins = OcrTextUtils.allMatches(work, '(?<![0-9])([1-9][0-9]{5})(?![0-9])', 1);
            if (!pins.isEmpty()) {
                pincode = pins[pins.size() - 1];
            }
        }

        // 10. Other details
        String issue = OcrTextUtils.normalizeDate(OcrTextUtils.firstGroup(work, '(?i)Issue\\s*Date\\s*[:\\-]?\\s*([0-9/\\-. ]{8,12})', 1));
        if (issue != null) {
            other.put('Issue Date', issue);
        }
        String download = OcrTextUtils.normalizeDate(OcrTextUtils.firstGroup(work, '(?i)Download\\s*Date\\s*[:\\-]?\\s*([0-9/\\-. ]{8,12})', 1));
        if (download != null) {
            other.put('Download Date', download);
        }
        String mobile = OcrTextUtils.firstGroup(work, '(?i)Mobile\\s*(?:No\\.?|Number)?\\s*[:\\-]?\\s*(\\+?[0-9Xx][0-9Xx ]{8,14}[0-9Xx])', 1);
        if (mobile != null) {
            other.put('Mobile', mobile.trim());
        }

        // 11. Checks
        Boolean looksPan = Pattern.compile('(?i)income\\s*tax|permanent\\s*account').matcher(text).find();
        if (aadhaar == null && looksPan) {
            p.errorCode = 'WRONG_DOCUMENT';
            p.errorMessage = 'This looks like a PAN Card, not an Aadhaar Card. Change the Document Type or upload the Aadhaar.';
            return p;
        }
        if (aadhaar == null && fullName == null && dob == null && address == null) {
            p.errorCode = 'UNREADABLE';
            p.errorMessage = 'Could not read Aadhaar details. Upload a clearer, straight, well-lit scan (front and back).';
            return p;
        }
        if (aadhaar == null) {
            p.warnings.add('Aadhaar number not found. If the card is a photo, retake it straight and sharp.');
        }
        if (address == null) {
            p.warnings.add('Address not found: it is printed on the BACK side. Upload a file with both sides to get it.');
        }

        p.data.put('fullName', fullName);
        p.data.put('aadhaarNumber', aadhaar);
        p.data.put('dob', dob);
        p.data.put('gender', gender);
        p.data.put('careOf', careOf);
        p.data.put('address', address);
        p.data.put('pincode', pincode);
        p.data.put('vid', vid);
        p.data.put('otherDetails', other);
        for (String k : new List<String>{ 'fullName', 'aadhaarNumber', 'dob', 'gender', 'careOf', 'address', 'pincode' }) {
            DocumentTextParser.count(p, p.data.get(k));
        }
        return p;
    }

    /** Step 3 in detail. */
    @TestVisible
    private static String findAadhaarNumber(String work, DocumentTextParser.Parsed p) {
        Map<String, Integer> seen = new Map<String, Integer>();
        List<String> orderList = new List<String>();
        Matcher m = Pattern.compile('(?<![0-9])([0-9]{4}) ?([0-9]{4}) ?([0-9]{4})(?![0-9])').matcher(work);
        while (m.find()) {
            String digits = m.group(1) + m.group(2) + m.group(3);
            // Aadhaar numbers never start with 0 or 1.
            if (digits.startsWith('0') || digits.startsWith('1')) {
                continue;
            }
            if (!seen.containsKey(digits)) {
                seen.put(digits, 0);
                orderList.add(digits);
            }
            seen.put(digits, seen.get(digits) + 1);
        }
        String best = null;
        Integer bestScore = -1;
        for (String d : orderList) {
            Integer score = seen.get(d) + (OcrTextUtils.verhoeffValid(d) ? 100 : 0);
            if (score > bestScore) {
                best = d;
                bestScore = score;
            }
        }
        if (best != null) {
            if (!OcrTextUtils.verhoeffValid(best)) {
                p.warnings.add('The Aadhaar number failed the checksum test: one digit may be misread. Please compare it with the card.');
            }
            return OcrTextUtils.groupsOf4(best);
        }
        // Masked Aadhaar: XXXX XXXX 1234
        String masked = OcrTextUtils.firstGroup(work, '(?i)(?<![A-Za-z0-9])([X*]{4}\\s?[X*]{4}\\s?[0-9]{4})(?![0-9])', 1);
        if (masked != null) {
            String compact = masked.toUpperCase().replace('*', 'X').replaceAll('\\s', '');
            p.warnings.add('This is a masked Aadhaar: only the last 4 digits are printed.');
            return OcrTextUtils.groupsOf4(compact);
        }
        return null;
    }

    /** Repair OCR look-alikes only inside short tokens that already contain a digit ("2O45" -> "2045"; "VID" stays). */
    @TestVisible
    private static String fixNumberTokens(String line) {
        List<String> out = new List<String>();
        for (String token : line.split(' ')) {
            Boolean hasDigit = Pattern.compile('[0-9]').matcher(token).find();
            out.add(hasDigit && token.length() <= 5 ? OcrTextUtils.fixDigits(token) : token);
        }
        return String.join(out, ' ');
    }

    /** Step 6: nearest name-looking line above the DOB / Year of Birth line. */
    private static String nameAboveDob(List<String> ls) {
        Integer dobIdx = indexOfLine(ls, '(?i).*(DOB|D\\.O\\.B|Date\\s*of\\s*Birth|Year\\s*of\\s*Birth|YOB).*');
        if (dobIdx < 0) {
            return null;
        }
        for (Integer i = dobIdx - 1; i >= Math.max(0, dobIdx - 4); i--) {
            String candidate = ls[i];
            if (OcrTextUtils.hasNonAscii(candidate)) {
                continue; // Hindi name line
            }
            if (OcrTextUtils.isNameLine(candidate)) {
                return candidate;
            }
        }
        return null;
    }

    /** Step 8: lines of the English address. */
    private static List<String> addressBlock(List<String> ls, Integer toIdx, String fullName) {
        List<String> out = new List<String>();
        Integer start = -1;
        for (Integer i = 0; i < ls.size(); i++) {
            Matcher m = Pattern.compile('(?i)^address\\s*[:\\-]?\\s*(.*)$').matcher(ls[i]);
            if (m.matches()) {
                start = i;
                String rest = m.group(1).trim();
                if (rest.length() > 0 && !OcrTextUtils.hasNonAscii(rest)) {
                    out.add(rest);
                }
                break;
            }
        }
        if (start < 0 && toIdx >= 0) {
            // e-Aadhaar letter: To / Name / S/O ... / address lines / pincode
            start = toIdx + (fullName != null ? 1 : 0);
        }
        if (start < 0) {
            return out;
        }
        for (Integer i = start + 1; i < ls.size() && i <= start + 8; i++) {
            String line = ls[i];
            if (OcrTextUtils.hasNonAscii(line)) {
                continue;
            }
            if (Pattern.compile('(?i)(www\\.|uidai|help@|1947|aadhaar|vid\\b|issue\\s*date|download)').matcher(line).find()) {
                if (!out.isEmpty()) {
                    break;
                }
                continue;
            }
            if (Pattern.compile('(?<![0-9])[0-9]{4} ?[0-9]{4} ?[0-9]{4}(?![0-9])').matcher(line).find()) {
                break;
            }
            out.add(line);
            if (Pattern.compile('(?<![0-9])[1-9][0-9]{5}(?![0-9])').matcher(line).find()) {
                break; // pincode = end of address
            }
        }
        return out;
    }

    private static Integer indexOfLine(List<String> ls, String regex) {
        Pattern pt = Pattern.compile(regex);
        for (Integer i = 0; i < ls.size(); i++) {
            if (pt.matcher(ls[i]).matches()) {
                return i;
            }
        }
        return -1;
    }
}
