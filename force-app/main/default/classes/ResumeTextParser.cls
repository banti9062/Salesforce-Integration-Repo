/**
 * ResumeTextParser
 * ----------------
 * Turns resume text (from PDF text layer, DOCX, or OCR of an image) into the Resume JSON.
 *
 * Resumes have no fixed layout, so this parser works in two passes:
 *
 *  PASS 1 - CONTACT DETAILS (anywhere in the text, fixed patterns)
 *    email      : name@domain.tld
 *    phone      : 10-13 digits, optional +91 / spaces / dashes (years like 2019-2021 have
 *                 only 8 digits, so they are never taken as a phone)
 *    links      : URLs; the linkedin.com one goes to linkedInUrl, others to otherLinks
 *    fullName   : first name-looking line in the first 6 lines (or a "Name:" label)
 *    location   : "Address:/Location:/City:" label
 *    totalExperienceYears : only when written, e.g. "5+ years of experience" -> 5
 *
 *  PASS 2 - SECTIONS
 *    Every line is checked against a list of known headings (SUMMARY, SKILLS,
 *    EXPERIENCE, EDUCATION, CERTIFICATIONS, PROJECTS, LANGUAGES, ...). The text between
 *    two headings belongs to the first one. Then each section has its own rule:
 *      skills          : split on commas, bullets, pipes; "Languages: Java, Apex" -> Java, Apex
 *      workExperience  : a job starts at a line with a date range ("Jan 2021 - Present").
 *                        Title/company come from that line and the line above it; the
 *                        bullets below are responsibilities. A part with a role word
 *                        (Developer, Engineer, Consultant...) is the designation, the
 *                        other part is the company.
 *      education       : a line with a degree word (B.Tech, MBA, 12th...) starts an entry;
 *                        institution = nearby line with University/College/Institute/School;
 *                        years and CGPA/% from the same lines.
 *      certifications  : one per line; year and well-known issuer (Salesforce, AWS...).
 *      projects        : a short non-bullet line is a project title, bullets are its
 *                        description, "Technologies:/Tech Stack:" lines are its technologies.
 *      languages       : comma separated list.
 *      achievements, hobbies, personal details -> otherDetails.
 *
 *  Honest limit: without AI, unusual layouts (two columns, tables, graphics) can put
 *  text in a different order. Always review the preview before saving.
 */
public with sharing class ResumeTextParser {
    private static final String BULLET = '^[\\u2022\\u25CF\\u25AA\\u25E6\\u2023\\u2043\\u00B7\\u27A2\\u25BA\\u2713\\u2714\\-*>o]+\\s+';
    private static final String MONTH = '(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.?';
    private static final String DATE_PART = '(?:' + MONTH + '\\s*\'?[0-9]{2,4}|[0-9]{1,2}\\s*[/\\-.]\\s*[0-9]{2,4}|(?:19|20)[0-9]{2})';
    private static final String RANGE = '(?i)(' + DATE_PART + ')\\s*(?:-|to|till|until)\\s*(' + DATE_PART + '|present|current|till\\s*date|now|ongoing|today)';

    private static final Map<String, List<String>> HEADINGS = new Map<String, List<String>>{
        'summary' => new List<String>{ 'summary', 'professional summary', 'profile', 'profile summary', 'career objective', 'objective', 'about me', 'career summary', 'professional profile', 'executive summary' },
        'skills' => new List<String>{ 'skills', 'technical skills', 'key skills', 'core competencies', 'skill set', 'skillset', 'technical expertise', 'areas of expertise', 'tools and technologies', 'tools & technologies', 'technologies', 'it skills', 'core skills', 'expertise' },
        'experience' => new List<String>{ 'experience', 'work experience', 'professional experience', 'employment history', 'work history', 'career history', 'employment', 'internships', 'internship', 'relevant experience', 'experience summary' },
        'education' => new List<String>{ 'education', 'academic qualification', 'academic qualifications', 'educational qualification', 'educational qualifications', 'academics', 'qualifications', 'academic details', 'education details', 'academic background' },
        'certifications' => new List<String>{ 'certifications', 'certificates', 'certification', 'licenses & certifications', 'licenses and certifications', 'certifications & trainings', 'trainings', 'courses' },
        'projects' => new List<String>{ 'projects', 'academic projects', 'key projects', 'personal projects', 'project experience', 'project details', 'project' },
        'languages' => new List<String>{ 'languages', 'languages known', 'language known', 'language' },
        'achievements' => new List<String>{ 'achievements', 'awards', 'accomplishments', 'honors', 'honours', 'awards & achievements', 'achievements & awards' },
        'hobbies' => new List<String>{ 'hobbies', 'interests', 'hobbies & interests', 'hobbies and interests' },
        'personal' => new List<String>{ 'personal details', 'personal information', 'personal profile', 'personal info' },
        'ignore' => new List<String>{ 'declaration', 'references', 'contact', 'contact details', 'contact information' }
    };
    private static Map<String, String> headingLookup;
    /**
     * "Heading: content" on one line only switches section for these labels. Labels such as
     * "Languages:" or "Technologies:" are usually sub-labels INSIDE Skills / Projects.
     */
    private static final Set<String> INLINE_HEADINGS = new Set<String>{
        'skills', 'technical skills', 'key skills', 'core skills', 'summary', 'objective', 'career objective',
        'hobbies', 'interests', 'achievements', 'awards', 'certifications'
    };

    private static final List<String> ROLE_WORDS = new List<String>{
        'developer', 'engineer', 'consultant', 'analyst', 'manager', 'intern', 'lead', 'architect',
        'administrator', 'admin', 'designer', 'specialist', 'associate', 'executive', 'trainee',
        'director', 'officer', 'head', 'tester', 'programmer', 'scientist', 'coordinator', 'technician'
    };
    private static final List<String> ISSUERS = new List<String>{
        'Salesforce', 'Trailhead', 'AWS', 'Amazon', 'Microsoft', 'Google', 'Oracle', 'Cisco', 'IBM',
        'Coursera', 'Udemy', 'NPTEL', 'MuleSoft', 'Copado', 'Scrum Alliance', 'PMI', 'Meta', 'HackerRank', 'Infosys'
    };

    public static DocumentTextParser.Parsed parse(String text) {
        DocumentTextParser.Parsed p = new DocumentTextParser.Parsed();
        List<String> ls = OcrTextUtils.lines(text);

        // ---------------- PASS 1: contact details
        // PDFs (e.g. Canva) sometimes split an email: "name@gmail. com" -> "name@gmail.com"
        text = text.replaceAll('(@[A-Za-z0-9\\-]+(?:\\.[A-Za-z0-9\\-]+)*)\\.\\s+(com|in|org|net|co|io|edu|ai|dev|me)\\b', '$1.$2');
        String email = OcrTextUtils.firstGroup(text, '([A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,})', 1);
        String noEmails = text.replaceAll('[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}', ' ');
        String phone = findPhone(noEmails);

        List<Object> otherLinks = new List<Object>();
        String linkedIn = null;
        Set<String> seenLinks = new Set<String>();
        Matcher lm = Pattern.compile('(?i)((?:https?://|www\\.)[^\\s,;|()<>]+|(?:[a-z0-9\\-]+\\.)+(?:com|in|io|dev|me|org|net|app|co|site)/[^\\s,;|()<>]+)').matcher(noEmails);
        while (lm.find()) {
            String url = lm.group(1).replaceAll('[.)]+$', '');
            if (!seenLinks.add(url.toLowerCase())) {
                continue;
            }
            if (url.toLowerCase().contains('linkedin.com')) {
                // Keep the longest one: the visible text may be shortened, the link target is complete.
                if (linkedIn == null || url.length() > linkedIn.length()) {
                    linkedIn = url;
                }
            } else {
                otherLinks.add(url);
            }
        }

        String fullName = OcrTextUtils.firstGroup(text, '(?im)^\\s*(?:full\\s*)?name\\s*[:\\-]\\s*([A-Za-z][A-Za-z .\']{2,60})$', 1);
        if (fullName == null) {
            for (Integer i = 0; i < Math.min(6, ls.size()); i++) {
                String line = ls[i];
                if (headingKey(line) != null) {
                    continue;
                }
                if (OcrTextUtils.isNameLine(line) && line.split('\\s+').size() >= 2) {
                    fullName = line;
                    break;
                }
            }
        }
        String location = OcrTextUtils.firstGroup(text, '(?im)^\\s*(?:address|location|current\\s*location|city)\\s*[:\\-]\\s*(.{3,120})$', 1);

        // ---------------- PASS 2: sections
        Map<String, List<String>> sections = splitSections(ls);

        String summary = sections.containsKey('summary') ? String.join(stripBullets(sections.get('summary')), ' ') : null;
        Decimal years = null;
        String expText = OcrTextUtils.firstGroup(
            (summary == null ? '' : summary + '\n') + String.join(firstLines(ls, 25), '\n'),
            '(?i)([0-9]{1,2}(?:\\.[0-9])?)\\s*\\+?\\s*(?:years|yrs)\\b[^\\n]{0,40}experience',
            1
        );
        if (expText != null) {
            years = Decimal.valueOf(expText);
        }

        List<Object> skills = parseSkills(sections.get('skills'));
        List<Object> work = parseWork(sections.get('experience'));
        List<Object> education = parseEducation(sections.get('education'));
        List<Object> certifications = parseCertifications(sections.get('certifications'));
        List<Object> projects = parseProjects(sections.get('projects'));
        List<Object> languages = splitList(sections.get('languages'), 20);

        String currentDesignation = null;
        String currentCompany = null;
        if (!work.isEmpty()) {
            OcrTextUtils.JsonObj firstJob = (OcrTextUtils.JsonObj) work[0];
            currentDesignation = (String) firstJob.get('designation');
            currentCompany = (String) firstJob.get('company');
        }

        OcrTextUtils.JsonObj other = new OcrTextUtils.JsonObj();
        Map<String, String> labels = new Map<String, String>{
            'Date of Birth' => '(?im)^\\s*(?:date\\s*of\\s*birth|dob|d\\.o\\.b)\\s*[:\\-]\\s*(.{4,40})$',
            'Gender' => '(?im)^\\s*(?:gender|sex)\\s*[:\\-]\\s*([A-Za-z]{4,12})\\s*$',
            'Nationality' => '(?im)^\\s*nationality\\s*[:\\-]\\s*([A-Za-z ]{3,30})$',
            'Marital Status' => '(?im)^\\s*marital\\s*status\\s*[:\\-]\\s*([A-Za-z ]{3,20})$',
            'Notice Period' => '(?im)notice\\s*period\\s*[:\\-]\\s*(.{2,40})$',
            'Current CTC' => '(?im)current\\s*(?:ctc|salary)\\s*[:\\-]\\s*(.{2,40})$',
            'Expected CTC' => '(?im)expected\\s*(?:ctc|salary)\\s*[:\\-]\\s*(.{2,40})$',
            'Father\'s Name' => '(?im)^\\s*father\'?s?\\s*name\\s*[:\\-]\\s*(.{3,60})$'
        };
        for (String label : labels.keySet()) {
            String v = OcrTextUtils.firstGroup(text, labels.get(label), 1);
            if (v != null) {
                other.put(label, v.trim());
            }
        }
        if (sections.containsKey('achievements')) {
            other.put('Achievements', String.join(stripBullets(sections.get('achievements')), '; '));
        }
        if (sections.containsKey('hobbies')) {
            other.put('Hobbies', String.join(stripBullets(sections.get('hobbies')), ', '));
        }

        // ---------------- checks
        if (email == null && phone == null && fullName == null && sections.isEmpty()) {
            p.errorCode = 'UNREADABLE';
            p.errorMessage = 'Could not find resume details (no name, email, phone or sections). Upload a clearer file or the original PDF/DOCX.';
            return p;
        }
        if (sections.isEmpty()) {
            p.warnings.add('No section headings (Experience, Education, Skills...) were recognised, so only contact details were filled.');
        }
        if (linkedIn != null && Pattern.matches('(?i).*(/in/?|-|/)$', linkedIn)) {
            p.warnings.add('The LinkedIn URL looks cut off in the document ("' + linkedIn + '"). Please complete it before saving.');
        }

        p.data.put('fullName', fullName);
        p.data.put('email', email == null ? null : email.toLowerCase());
        p.data.put('phone', phone);
        p.data.put('location', OcrTextUtils.blankToNull(location));
        p.data.put('linkedInUrl', linkedIn);
        p.data.put('otherLinks', otherLinks);
        p.data.put('currentDesignation', currentDesignation);
        p.data.put('currentCompany', currentCompany);
        p.data.put('totalExperienceYears', years);
        p.data.put('professionalSummary', OcrTextUtils.blankToNull(summary));
        p.data.put('skills', skills);
        p.data.put('workExperience', work);
        p.data.put('education', education);
        p.data.put('certifications', certifications);
        p.data.put('projects', projects);
        p.data.put('languages', languages);
        p.data.put('otherDetails', other);
        for (String k : new List<String>{ 'fullName', 'email', 'phone', 'skills', 'workExperience', 'education' }) {
            DocumentTextParser.count(p, p.data.get(k));
        }
        return p;
    }

    // ================================================================ sections
    /** Returns the section key if the line is a heading ("EXPERIENCE", "Technical Skills:"). */
    @TestVisible
    private static String headingKey(String line) {
        if (headingLookup == null) {
            headingLookup = new Map<String, String>();
            for (String key : HEADINGS.keySet()) {
                for (String h : HEADINGS.get(key)) {
                    headingLookup.put(h, key);
                }
            }
        }
        if (line.length() > 45) {
            return null;
        }
        String norm = line.toLowerCase().replaceAll('[^a-z& ]', ' ').replaceAll('\\s+', ' ').trim();
        return headingLookup.get(norm);
    }

    /** "Skills: Apex, LWC" -> heading 'skills' + inline content "Apex, LWC". */
    private static Map<String, List<String>> splitSections(List<String> ls) {
        Map<String, List<String>> sections = new Map<String, List<String>>();
        String current = null;
        for (String line : ls) {
            String key = headingKey(line);
            String inline = null;
            if (key == null) {
                Integer colon = line.indexOf(':');
                if (colon > 2 && colon < 40) {
                    String label = line.substring(0, colon).toLowerCase().replaceAll('[^a-z& ]', ' ').replaceAll('\\s+', ' ').trim();
                    String k2 = INLINE_HEADINGS.contains(label) ? headingKey(label) : null;
                    if (k2 != null && k2 != current) {
                        key = k2;
                        inline = line.substring(colon + 1).trim();
                    }
                }
            }
            if (key != null) {
                current = key;
                if (!sections.containsKey(key)) {
                    sections.put(key, new List<String>());
                }
                if (String.isNotBlank(inline)) {
                    sections.get(key).add(inline);
                }
                continue;
            }
            if (current != null && current != 'ignore') {
                sections.get(current).add(line);
            }
        }
        sections.remove('ignore');
        for (String k : new List<String>(sections.keySet())) {
            if (sections.get(k).isEmpty()) {
                sections.remove(k);
            }
        }
        return sections;
    }

    private static Boolean isBullet(String line) {
        return Pattern.compile(BULLET).matcher(line).find();
    }

    private static String stripBullet(String line) {
        return line.replaceFirst(BULLET, '').trim();
    }

    private static List<String> stripBullets(List<String> lines) {
        List<String> out = new List<String>();
        if (lines != null) {
            for (String l : lines) {
                String s = stripBullet(l);
                if (s.length() > 0) {
                    out.add(s);
                }
            }
        }
        return out;
    }

    private static List<String> firstLines(List<String> ls, Integer n) {
        List<String> out = new List<String>();
        for (Integer i = 0; i < Math.min(n, ls.size()); i++) {
            out.add(ls[i]);
        }
        return out;
    }

    // ================================================================ contact
    @TestVisible
    private static String findPhone(String text) {
        Matcher m = Pattern.compile('(?<![0-9A-Za-z])(\\+?[0-9][0-9 ()\\-]{8,17}[0-9])(?![0-9])').matcher(text);
        while (m.find()) {
            String candidate = m.group(1).trim();
            Integer digits = OcrTextUtils.digitsOnly(candidate).length();
            if (digits >= 10 && digits <= 13 && !Pattern.compile(RANGE).matcher(candidate).find()) {
                return candidate;
            }
        }
        return null;
    }

    // ================================================================ skills / lists
    private static List<Object> parseSkills(List<String> lines) {
        List<Object> out = new List<Object>();
        Set<String> seen = new Set<String>();
        for (String raw : stripBullets(lines)) {
            String line = raw;
            Integer colon = line.indexOf(':');
            if (colon > 0 && colon < 40) {
                line = line.substring(colon + 1); // "Languages: Java, Apex"
            }
            for (String part : line.split('\\s*(?:,|;|\\||\\u2022|\\u25CF|\\s{2,}|\\s-\\s)\\s*')) {
                String s = part.trim().replaceAll('^[.\\-]+|[.]+$', '').trim();
                if (s.length() >= 1 && s.length() <= 50 && seen.add(s.toLowerCase())) {
                    out.add(s);
                }
                if (out.size() >= 150) {
                    return out;
                }
            }
        }
        return out;
    }

    private static List<Object> splitList(List<String> lines, Integer max) {
        List<Object> out = new List<Object>();
        Set<String> seen = new Set<String>();
        for (String line : stripBullets(lines)) {
            for (String part : line.split('\\s*(?:,|;|\\||\\u2022)\\s*')) {
                String s = part.trim();
                if (s.length() > 0 && s.length() <= 40 && seen.add(s.toLowerCase())) {
                    out.add(s);
                }
            }
            if (out.size() >= max) {
                break;
            }
        }
        return out;
    }

    // ================================================================ work experience
    @TestVisible
    private static List<Object> parseWork(List<String> lines) {
        List<Object> jobs = new List<Object>();
        if (lines == null) {
            return jobs;
        }
        Pattern rangeP = Pattern.compile(RANGE);
        List<Integer> rangeIdx = new List<Integer>();
        for (Integer i = 0; i < lines.size(); i++) {
            if (rangeP.matcher(lines[i]).find()) {
                rangeIdx.add(i);
            }
        }
        if (rangeIdx.isEmpty()) {
            return jobs;
        }
        // Each job's header may also use the line above its date line.
        List<Integer> headerStart = new List<Integer>();
        for (Integer j = 0; j < rangeIdx.size(); j++) {
            Integer r = rangeIdx[j];
            Integer prevLimit = j == 0 ? 0 : rangeIdx[j - 1] + 1;
            Integer start = r;
            if (r - 1 >= prevLimit && !isBullet(lines[r - 1]) && lines[r - 1].length() <= 90) {
                start = r - 1;
            }
            headerStart.add(start);
        }
        for (Integer j = 0; j < rangeIdx.size(); j++) {
            Integer r = rangeIdx[j];
            Matcher m = rangeP.matcher(lines[r]);
            m.find();
            String startDate = m.group(1).trim();
            String endDate = m.group(2).trim();
            if (Pattern.matches('(?i)current|till\\s*date|now|ongoing|today|present', endDate)) {
                endDate = 'Present';
            }
            String rest = lines[r].substring(0, m.start()) + ' ' + lines[r].substring(m.end());
            rest = rest.replaceAll('[()\\[\\]]', ' ').replaceAll('\\s+', ' ').replaceAll('^[\\s|,\\-:]+|[\\s|,\\-:]+$', '');

            List<String> parts = new List<String>();
            if (headerStart[j] < r) {
                parts.addAll(splitHeader(stripBullet(lines[headerStart[j]])));
            }
            parts.addAll(splitHeader(rest));

            String designation = null;
            String company = null;
            String location = null;
            for (String part : parts) {
                if (designation == null && hasRoleWord(part)) {
                    designation = part;
                } else if (company == null) {
                    company = part;
                } else if (location == null && part.length() <= 40) {
                    location = part;
                }
            }

            Integer bodyEnd = j + 1 < rangeIdx.size() ? headerStart[j + 1] : lines.size();
            List<Object> resp = new List<Object>();
            for (Integer i = r + 1; i < bodyEnd; i++) {
                String b = stripBullet(lines[i]);
                if (b.length() == 0) {
                    continue;
                }
                // A wrapped line (no bullet, starts lowercase) continues the previous bullet.
                if (!isBullet(lines[i]) && !resp.isEmpty() && Pattern.matches('[a-z].*', b)) {
                    resp[resp.size() - 1] = ((String) resp[resp.size() - 1]) + ' ' + b;
                } else {
                    resp.add(b);
                }
            }
            jobs.add(
                new OcrTextUtils.JsonObj()
                    .put('company', company)
                    .put('designation', designation)
                    .put('location', location)
                    .put('startDate', startDate)
                    .put('endDate', endDate)
                    .put('responsibilities', resp)
            );
        }
        return jobs;
    }

    private static List<String> splitHeader(String header) {
        List<String> out = new List<String>();
        if (String.isBlank(header)) {
            return out;
        }
        for (String part : header.split('\\s+(?:\\||at|@|-|,)\\s+|\\s*\\|\\s*|,\\s+')) {
            String t = part.trim();
            if (t.length() > 1) {
                out.add(t);
            }
        }
        return out;
    }

    private static Boolean hasRoleWord(String s) {
        String l = s.toLowerCase();
        for (String w : ROLE_WORDS) {
            if (Pattern.compile('\\b' + w + '\\b').matcher(l).find()) {
                return true;
            }
        }
        return false;
    }

    // ================================================================ education
    private static final String DEGREE = '(?i)\\b(b\\.?\\s?tech|m\\.?\\s?tech|b\\.?\\s?e\\b|m\\.?\\s?e\\b|b\\.?\\s?sc|m\\.?\\s?sc|b\\.?\\s?com|m\\.?\\s?com|b\\.?\\s?c\\.?\\s?a|m\\.?\\s?c\\.?\\s?a|b\\.?\\s?b\\.?\\s?a|m\\.?\\s?b\\.?\\s?a|b\\.?\\s?a\\b|m\\.?\\s?a\\b|ph\\.?\\s?d|bachelor[a-z\']*(?: of [a-z]+(?: (?!in\\b|from\\b|at\\b|and\\b)[a-z]+){0,2})?|master[a-z\']*(?: of [a-z]+(?: (?!in\\b|from\\b|at\\b|and\\b)[a-z]+){0,2})?|diploma|pgdm|post\\s*graduat[a-z]*|graduat[a-z]*|12th|10th|xii|x\\b|hsc|ssc|intermediate|matriculation|higher\\s*secondary|secondary)';
    private static final String INSTITUTE = '(?i)(university|college|institute|school|vidyalaya|academy|iit|nit|iiit|polytechnic|campus|board)';

    @TestVisible
    private static List<Object> parseEducation(List<String> lines) {
        List<Object> out = new List<Object>();
        if (lines == null) {
            return out;
        }
        List<String> ls = stripBullets(lines);
        Pattern degreeP = Pattern.compile(DEGREE);
        List<Integer> degreeIdx = new List<Integer>();
        for (Integer i = 0; i < ls.size(); i++) {
            if (degreeP.matcher(ls[i]).find()) {
                degreeIdx.add(i);
            }
        }
        for (Integer j = 0; j < degreeIdx.size(); j++) {
            Integer d = degreeIdx[j];
            Integer winFrom = (j == 0) ? Math.max(0, d - 1) : Math.max(degreeIdx[j - 1] + 1, d - 1);
            Integer winTo = (j + 1 < degreeIdx.size()) ? degreeIdx[j + 1] - 1 : Math.min(ls.size() - 1, d + 2);
            if (j + 1 < degreeIdx.size() && winTo >= degreeIdx[j + 1] - 1 && winTo > d) {
                winTo = Math.max(d, degreeIdx[j + 1] - 2); // leave the line above the next degree to it
            }
            List<String> window = new List<String>();
            for (Integer i = winFrom; i <= winTo; i++) {
                window.add(ls[i]);
            }
            String windowText = String.join(window, ' \n ');

            Matcher dm = degreeP.matcher(ls[d]);
            dm.find();
            String degree = dm.group(1).trim();
            // Only the text right after the degree, up to a column gap (3+ spaces).
            String afterDegree = ls[d].substring(dm.end()).split('\\s{3,}')[0];
            String field = OcrTextUtils.firstGroup(
                afterDegree,
                '(?i)^\\s*(?:in|of|-|,|\\(|:)?\\s*([A-Za-z&. ]{3,60}?)\\s*(?:\\)|,|\\||-|from|at|$|[0-9])',
                1
            );
            if (field != null && Pattern.compile(INSTITUTE).matcher(field).find()) {
                field = null;
            }

            String institution = null;
            for (String w : window) {
                if (Pattern.compile(INSTITUTE).matcher(w).find()) {
                    institution = w.replaceAll(RANGE, ' ').replaceAll('(?:19|20)[0-9]{2}', ' ');
                    // If the degree is on the same line, keep only the institute part.
                    List<String> bits = institution.split('\\s*(?:,|\\||\\s-\\s)\\s*');
                    for (String b : bits) {
                        if (Pattern.compile(INSTITUTE).matcher(b).find()) {
                            institution = b;
                            break;
                        }
                    }
                    institution = institution.replaceAll('(?i)(cgpa|gpa|percentage|marks).*$', '').replaceAll('[\\s,|\\-:]+$', '').trim();
                    break;
                }
            }
            List<String> yrs = OcrTextUtils.allMatches(windowText, '(?<![0-9])((?:19|20)[0-9]{2})(?![0-9])', 1);
            String startYear = null;
            String endYear = null;
            if (yrs.size() >= 2) {
                startYear = yrs[0];
                endYear = yrs[1];
            } else if (yrs.size() == 1) {
                endYear = yrs[0];
            }
            String grade = OcrTextUtils.firstGroup(
                windowText,
                '(?i)((?:cgpa|gpa|sgpa|cpi)\\s*[:\\-]?\\s*[0-9]{1,2}(?:\\.[0-9]{1,2})?(?:\\s*/\\s*10)?|[0-9]{1,2}(?:\\.[0-9]{1,2})?\\s*(?:/\\s*10|cgpa|gpa)|[0-9]{2}(?:\\.[0-9]{1,2})?\\s*%)',
                1
            );
            out.add(
                new OcrTextUtils.JsonObj()
                    .put('institution', OcrTextUtils.blankToNull(institution))
                    .put('degree', degree)
                    .put('fieldOfStudy', OcrTextUtils.blankToNull(field))
                    .put('startYear', startYear)
                    .put('endYear', endYear)
                    .put('grade', grade == null ? null : grade.trim())
            );
        }
        return out;
    }

    // ================================================================ certifications
    private static List<Object> parseCertifications(List<String> lines) {
        List<Object> out = new List<Object>();
        for (String line : stripBullets(lines)) {
            String year = OcrTextUtils.firstGroup(line, '(?<![0-9])((?:19|20)[0-9]{2})(?![0-9])', 1);
            String name = line.replaceAll('[(\\[]?(?<![0-9])(?:19|20)[0-9]{2}(?![0-9])[)\\]]?', ' ').replaceAll('\\s+', ' ').replaceAll('[\\s,|\\-:]+$', '').trim();
            String issuer = null;
            for (String iss : ISSUERS) {
                if (name.toLowerCase().contains(iss.toLowerCase())) {
                    issuer = iss;
                    break;
                }
            }
            if (name.length() >= 3) {
                out.add(new OcrTextUtils.JsonObj().put('name', name).put('issuer', issuer).put('year', year));
            }
            if (out.size() >= 50) {
                break;
            }
        }
        return out;
    }

    // ================================================================ projects
    private static List<Object> parseProjects(List<String> lines) {
        List<Object> out = new List<Object>();
        if (lines == null) {
            return out;
        }
        Pattern techP = Pattern.compile('(?i)^(?:tech(?:nolog(?:y|ies))?(?:\\s*used)?|tech\\s*stack|tools(?:\\s*used)?|environment|skills\\s*used)\\s*[:\\-]\\s*(.+)$');
        OcrTextUtils.JsonObj current = null;
        List<String> descParts = null;
        List<Object> tech = null;
        for (String raw : lines) {
            String line = stripBullet(raw);
            if (line.length() == 0) {
                continue;
            }
            Matcher tm = techP.matcher(line);
            if (tm.matches()) {
                if (current != null) {
                    for (String t : tm.group(1).split('\\s*(?:,|;|\\|)\\s*')) {
                        if (t.trim().length() > 0) {
                            tech.add(t.trim());
                        }
                    }
                }
                continue;
            }
            // A title: not a bullet, not a sentence, and not starting with a past-tense verb
            // ("Developed ...", "Used ..." are description lines even without a bullet).
            Boolean pastVerb = Pattern.matches('(?i)[a-z]+ed\\b.*', line);
            Boolean title = !isBullet(raw) && line.length() <= 120 && !line.endsWith('.') && !Pattern.matches('[a-z].*', line) && !pastVerb;
            if (title || current == null) {
                if (current != null) {
                    current.put('description', descParts.isEmpty() ? null : String.join(descParts, ' '));
                    out.add(current);
                }
                current = new OcrTextUtils.JsonObj();
                descParts = new List<String>();
                tech = new List<Object>();
                String name = line.replaceAll(RANGE, ' ').replaceFirst('(?i)^project\\s*(?:name|title)?\\s*[:\\-]\\s*', '').replaceAll('[\\s|,\\-:]+$', '').trim();
                current.put('name', OcrTextUtils.blankToNull(name));
                current.put('description', null);
                current.put('technologies', tech);
                if (!title) {
                    descParts.add(line);
                }
            } else {
                descParts.add(line);
            }
        }
        if (current != null) {
            current.put('description', descParts.isEmpty() ? null : String.join(descParts, ' '));
            out.add(current);
        }
        return out;
    }
}
