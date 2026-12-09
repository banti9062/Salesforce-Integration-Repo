/**
 * OcrTextUtils
 * ------------
 * Small helpers shared by the three parsers (Aadhaar, PAN, Resume).
 *
 *  - JsonObj / toJson : build JSON with keys in a FIXED order (Apex maps do not
 *                       promise an order, our output schema does).
 *  - normalize/lines  : clean the raw OCR text and split it into trimmed lines.
 *  - date helpers     : find dates like 5-1-1990, 05/01/1990, 05.01.1990 -> "05/01/1990".
 *  - isNameLine       : "does this line look like a person's name?"
 *  - fixDigits        : undo typical OCR mistakes inside numbers (O->0, I->1, S->5, B->8).
 *  - verhoeffValid    : Aadhaar numbers carry a Verhoeff check digit, so we can tell
 *                       a correctly read number from a misread one.
 */
public with sharing class OcrTextUtils {
    // ------------------------------------------------------------------ ordered JSON
    public class JsonObj {
        public List<String> keys = new List<String>();
        public Map<String, Object> vals = new Map<String, Object>();

        public JsonObj put(String key, Object value) {
            if (!vals.containsKey(key)) {
                keys.add(key);
            }
            vals.put(key, value);
            return this;
        }
        public Object get(String key) {
            return vals.get(key);
        }
    }

    public static String toJson(JsonObj root) {
        JSONGenerator g = JSON.createGenerator(true); // true = pretty print
        write(g, root);
        return g.getAsString();
    }

    private static void write(JSONGenerator g, Object v) {
        if (v == null) {
            g.writeNull();
        } else if (v instanceof JsonObj) {
            JsonObj o = (JsonObj) v;
            g.writeStartObject();
            for (String k : o.keys) {
                g.writeFieldName(k);
                write(g, o.vals.get(k));
            }
            g.writeEndObject();
        } else if (v instanceof List<Object>) {
            g.writeStartArray();
            for (Object item : (List<Object>) v) {
                write(g, item);
            }
            g.writeEndArray();
        } else if (v instanceof Integer) {
            g.writeNumber((Integer) v);
        } else if (v instanceof Decimal) {
            g.writeNumber((Decimal) v);
        } else if (v instanceof Boolean) {
            g.writeBoolean((Boolean) v);
        } else {
            g.writeString(String.valueOf(v));
        }
    }

    // ------------------------------------------------------------------ text cleanup
    /** Unify line breaks, remove odd spaces, collapse repeated spaces inside a line. */
    public static String normalize(String raw) {
        if (raw == null) {
            return '';
        }
        String t = raw.replace('\r\n', '\n').replace('\r', '\n').replace('\t', ' ');
        t = t.replace(' ', ' ').replace('​', '').replace('‌', '').replace('‍', '');
        // Smart quotes / dashes from PDFs and Word -> plain ASCII.
        t = t.replace('‘', '\'').replace('’', '\'').replace('“', '"').replace('”', '"');
        t = t.replace('–', '-').replace('—', '-');
        List<String> out = new List<String>();
        for (String line : t.split('\n')) {
            // 2 spaces -> 1; 3+ spaces mark a column gap and are kept as exactly 3.
            out.add(line.replaceAll(' {4,}', '   ').replaceAll('(?<! ) {2}(?! )', ' ').trim());
        }
        return String.join(out, '\n');
    }

    /** Non-empty, trimmed lines. */
    public static List<String> lines(String text) {
        List<String> out = new List<String>();
        for (String line : text.split('\n')) {
            String t = line.trim();
            if (t.length() > 0) {
                out.add(t);
            }
        }
        return out;
    }

    /** True if the line has non-ASCII letters (e.g. Hindi), so it is not the English copy. */
    public static Boolean hasNonAscii(String s) {
        return Pattern.compile('[^\\x00-\\x7F]').matcher(s).find();
    }

    public static String asciiOnly(String s) {
        return s == null ? null : s.replaceAll('[^\\x00-\\x7F]', ' ').replaceAll(' {2,}', ' ').trim();
    }

    // ------------------------------------------------------------------ regex helpers
    /** First match of a group, or null. Pattern flags like (?i) go inside the regex. */
    public static String firstGroup(String text, String regex, Integer groupNo) {
        Matcher m = Pattern.compile(regex).matcher(text);
        return m.find() ? m.group(groupNo) : null;
    }

    public static List<String> allMatches(String text, String regex, Integer groupNo) {
        List<String> out = new List<String>();
        Matcher m = Pattern.compile(regex).matcher(text);
        while (m.find()) {
            out.add(m.group(groupNo));
        }
        return out;
    }

    public static String blankToNull(String s) {
        if (s == null) {
            return null;
        }
        s = s.trim();
        return s.length() == 0 ? null : s;
    }

    // ------------------------------------------------------------------ dates
    public static final String DATE_REGEX = '(?<![0-9])(\\d{1,2})\\s*[/\\-.]\\s*(\\d{1,2})\\s*[/\\-.]\\s*((?:19|20)\\d{2})(?![0-9])';

    /** "5-1-1990" -> "05/01/1990"; null if not a valid calendar date. */
    public static String normalizeDate(String text) {
        if (text == null) {
            return null;
        }
        Matcher m = Pattern.compile(DATE_REGEX).matcher(text);
        if (!m.find()) {
            return null;
        }
        Integer d = Integer.valueOf(m.group(1));
        Integer mo = Integer.valueOf(m.group(2));
        Integer y = Integer.valueOf(m.group(3));
        if (d < 1 || d > 31 || mo < 1 || mo > 12) {
            return null;
        }
        return String.valueOf(d).leftPad(2, '0') + '/' + String.valueOf(mo).leftPad(2, '0') + '/' + y;
    }

    // ------------------------------------------------------------------ names
    private static final Set<String> NOT_NAME_WORDS = new Set<String>{
        'government', 'govt', 'india', 'income', 'tax', 'department', 'permanent', 'account', 'number',
        'card', 'male', 'female', 'transgender', 'dob', 'birth', 'address', 'signature', 'unique',
        'identification', 'authority', 'aadhaar', 'aadhar', 'enrolment', 'enrollment', 'issue', 'date',
        'father', 'fathers', 'name', 'year', 'vid', 'mobile', 'help', 'www', 'uidai', 'gov', 'resume',
        'curriculum', 'vitae', 'download', 'proof', 'identity', 'citizenship', 'to', 'of', 'the', 'and',
        'email', 'phone', 'contact', 'profile', 'summary', 'objective', 'experience', 'education', 'skills'
    };

    /** A name line: only letters, spaces, dots, apostrophes; 1-5 words; no form keywords. */
    public static Boolean isNameLine(String s) {
        if (s == null) {
            return false;
        }
        s = s.trim();
        if (s.length() < 3 || s.length() > 60 || !Pattern.matches('[A-Za-z][A-Za-z .\']+', s)) {
            return false;
        }
        List<String> words = s.split('\\s+');
        if (words.size() > 5) {
            return false;
        }
        Integer letters = 0;
        for (String w : words) {
            String lw = w.toLowerCase().replaceAll('[^a-z]', '');
            if (NOT_NAME_WORDS.contains(lw)) {
                return false;
            }
            letters += lw.length();
        }
        return letters >= 3;
    }

    // ------------------------------------------------------------------ numbers
    /** OCR often reads digits as look-alike letters; map them back. */
    public static String fixDigits(String s) {
        return s.replace('O', '0').replace('o', '0').replace('D', '0').replace('Q', '0')
            .replace('I', '1').replace('l', '1').replace('|', '1').replace('i', '1')
            .replace('S', '5').replace('s', '5').replace('B', '8').replace('Z', '2').replace('z', '2')
            .replace('G', '6').replace('b', '6').replace('g', '9').replace('q', '9');
    }

    /** And the other way round for positions that must be letters (PAN). */
    public static String fixLetters(String s) {
        return s.replace('0', 'O').replace('1', 'I').replace('5', 'S').replace('8', 'B')
            .replace('2', 'Z').replace('6', 'G').replace('4', 'A').replace('7', 'T');
    }

    public static String digitsOnly(String s) {
        return s == null ? '' : s.replaceAll('[^0-9]', '');
    }

    /** "123456789012" -> "1234 5678 9012" (groups of 4). */
    public static String groupsOf4(String digits) {
        List<String> parts = new List<String>();
        for (Integer i = 0; i < digits.length(); i += 4) {
            parts.add(digits.substring(i, Math.min(i + 4, digits.length())));
        }
        return String.join(parts, ' ');
    }

    // Verhoeff tables (used by UIDAI for the last digit of every Aadhaar number).
    private static final List<List<Integer>> VD = new List<List<Integer>>{
        new List<Integer>{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 },
        new List<Integer>{ 1, 2, 3, 4, 0, 6, 7, 8, 9, 5 },
        new List<Integer>{ 2, 3, 4, 0, 1, 7, 8, 9, 5, 6 },
        new List<Integer>{ 3, 4, 0, 1, 2, 8, 9, 5, 6, 7 },
        new List<Integer>{ 4, 0, 1, 2, 3, 9, 5, 6, 7, 8 },
        new List<Integer>{ 5, 9, 8, 7, 6, 0, 4, 3, 2, 1 },
        new List<Integer>{ 6, 5, 9, 8, 7, 1, 0, 4, 3, 2 },
        new List<Integer>{ 7, 6, 5, 9, 8, 2, 1, 0, 4, 3 },
        new List<Integer>{ 8, 7, 6, 5, 9, 3, 2, 1, 0, 4 },
        new List<Integer>{ 9, 8, 7, 6, 5, 4, 3, 2, 1, 0 }
    };
    private static final List<List<Integer>> VP = new List<List<Integer>>{
        new List<Integer>{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 },
        new List<Integer>{ 1, 5, 7, 6, 2, 8, 3, 0, 9, 4 },
        new List<Integer>{ 5, 8, 0, 3, 7, 9, 6, 1, 4, 2 },
        new List<Integer>{ 8, 9, 1, 6, 0, 4, 3, 5, 2, 7 },
        new List<Integer>{ 9, 4, 5, 3, 1, 2, 6, 8, 7, 0 },
        new List<Integer>{ 4, 2, 8, 6, 5, 7, 3, 9, 0, 1 },
        new List<Integer>{ 2, 7, 9, 3, 8, 0, 6, 4, 1, 5 },
        new List<Integer>{ 7, 0, 4, 6, 9, 1, 3, 2, 5, 8 }
    };

    public static Boolean verhoeffValid(String digits) {
        if (digits == null || !Pattern.matches('[0-9]+', digits)) {
            return false;
        }
        Integer c = 0;
        Integer n = digits.length();
        for (Integer i = 0; i < n; i++) {
            Integer digit = Integer.valueOf(digits.substring(n - 1 - i, n - i));
            c = VD[c][VP[Math.mod(i, 8)][digit]];
        }
        return c == 0;
    }
}
