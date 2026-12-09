/**
 * Tests for the Document OCR parsers and controller.
 * All sample text is made-up dummy data (not a real person or real ID numbers).
 */
@IsTest
private class DocumentOcrControllerTest {
    // 234567890124 is a dummy number chosen only because it passes the Verhoeff checksum.
    private static final String AADHAAR_TEXT = String.join(
        new List<String>{
            'GOVERNMENT OF INDIA',
            'Ramesh Kumar Sharma',
            'DOB: 15/08/1990',
            'MALE',
            '2345 6789 0124',
            'VID : 9134 5678 9012 3456',
            'Address:',
            'S/O: Suresh Sharma, 12 MG Road,',
            'Near City Mall, Jaipur, Rajasthan - 302001',
            'Issue Date: 01/02/2020'
        },
        '\n'
    );

    private static final String PAN_TEXT = String.join(
        new List<String>{
            'INCOME TAX DEPARTMENT',
            'GOVT. OF INDIA',
            'Permanent Account Number Card',
            'ABCPE1234F',
            'Name',
            'RAMESH KUMAR SHARMA',
            'Father\'s Name',
            'SURESH SHARMA',
            'Date of Birth',
            '15/08/1990'
        },
        '\n'
    );

    private static final String RESUME_TEXT = String.join(
        new List<String>{
            'Priya Verma',
            'Salesforce Developer',
            'priya.verma@example.com | +91 98765 43210 | linkedin.com/in/priya-verma-dev | github.com/priyav',
            'Location: Pune, Maharashtra',
            'PROFESSIONAL SUMMARY',
            'Salesforce Developer with 4+ years of experience in Apex, LWC and integrations.',
            'TECHNICAL SKILLS',
            'Languages: Apex, JavaScript, SOQL',
            'Salesforce: LWC, Flows, Agentforce',
            'EXPERIENCE',
            'Senior Salesforce Developer | Example Infotech',
            'Jan 2023 - Present',
            '• Built LWC components for document OCR.',
            '• Integrated payment links.',
            'Salesforce Developer, ABC Solutions',
            'Jun 2020 - Dec 2022',
            '• Developed Apex triggers and batch jobs.',
            'EDUCATION',
            'B.Tech in Computer Science',
            'XYZ Institute of Technology, 2016 - 2020, CGPA: 8.2/10',
            'CERTIFICATIONS',
            'Salesforce Certified Platform Developer I (2021)',
            'PROJECTS',
            'Document OCR Extractor',
            '• Extracts Aadhaar and PAN data using Tesseract.js.',
            'Technologies: LWC, Apex, Tesseract.js',
            'LANGUAGES',
            'English, Hindi'
        },
        '\n'
    );

    private static Map<String, Object> parseOk(String type, String text) {
        DocumentTextParser.ParseResult r = DocumentOcrController.parseDocumentText(type, text, 'pdf-text', null);
        Assert.isTrue(r.success, 'Parse failed: ' + r.message);
        return (Map<String, Object>) JSON.deserializeUntyped(r.json);
    }

    @IsTest
    static void aadhaarFields() {
        Map<String, Object> m = parseOk(DocumentTextParser.AADHAAR, AADHAAR_TEXT);
        Assert.areEqual('Aadhaar Card', m.get('documentType'));
        Assert.areEqual('Ramesh Kumar Sharma', m.get('fullName'));
        Assert.areEqual('2345 6789 0124', m.get('aadhaarNumber'));
        Assert.areEqual('15/08/1990', m.get('dob'));
        Assert.areEqual('Male', m.get('gender'));
        Assert.areEqual('S/O: Suresh Sharma', m.get('careOf'));
        Assert.areEqual('12 MG Road, Near City Mall, Jaipur, Rajasthan', m.get('address'));
        Assert.areEqual('302001', m.get('pincode'));
        Assert.areEqual('9134 5678 9012 3456', m.get('vid'));
        Map<String, Object> other = (Map<String, Object>) m.get('otherDetails');
        Assert.areEqual('01/02/2020', other.get('Issue Date'));
    }

    @IsTest
    static void aadhaarOcrMistakesAndChecksumWarning() {
        // "O" and "B" read instead of 0 and 8; last digit changed so the checksum fails.
        String text = 'Ramesh Kumar Sharma\nYear of Birth: 1990\nFEMALE\n2345 67B9 O125';
        DocumentTextParser.ParseResult r = DocumentOcrController.parseDocumentText(DocumentTextParser.AADHAAR, text, 'ocr', 55);
        Assert.isTrue(r.success);
        Map<String, Object> m = (Map<String, Object>) JSON.deserializeUntyped(r.json);
        Assert.areEqual('2345 6789 0125', m.get('aadhaarNumber'));
        Assert.areEqual('1990', m.get('dob'));
        Assert.areEqual('Female', m.get('gender'));
        Assert.isNull(m.get('address'));
        String all = String.join(r.warnings, ' ');
        Assert.isTrue(all.contains('checksum'), all);
        Assert.isTrue(all.contains('OCR confidence'), all);
    }

    @IsTest
    static void aadhaarMaskedAndWrongDocument() {
        Map<String, Object> m = parseOk(DocumentTextParser.AADHAAR, 'Ramesh Sharma\nDOB: 01/01/1990\nXXXX XXXX 0124');
        Assert.areEqual('XXXX XXXX 0124', m.get('aadhaarNumber'));

        DocumentTextParser.ParseResult r = DocumentOcrController.parseDocumentText(DocumentTextParser.AADHAAR, PAN_TEXT.replace('15/08/1990', ''), 'ocr', 90);
        Assert.isFalse(r.success);
    }

    @IsTest
    static void panFieldsAndRepair() {
        Map<String, Object> m = parseOk(DocumentTextParser.PAN, PAN_TEXT);
        Assert.areEqual('PAN Card', m.get('documentType'));
        Assert.areEqual('RAMESH KUMAR SHARMA', m.get('fullName'));
        Assert.areEqual('SURESH SHARMA', m.get('fatherName'));
        Assert.areEqual('15/08/1990', m.get('dob'));
        Assert.areEqual('ABCPE1234F', m.get('panNumber'));
        Assert.areEqual('Individual', m.get('panHolderType'));

        // Old layout without labels, OCR read "8" for "B" and "O" for "0".
        String old = 'INCOME TAX DEPARTMENT GOVT. OF INDIA\nRAMESH KUMAR SHARMA\nSURESH SHARMA\n15/08/1990\nPermanent Account Number\nA8CPE12O4F';
        Map<String, Object> m2 = parseOk(DocumentTextParser.PAN, old);
        Assert.areEqual('ABCPE1204F', m2.get('panNumber'));
        Assert.areEqual('RAMESH KUMAR SHARMA', m2.get('fullName'));
        Assert.areEqual('SURESH SHARMA', m2.get('fatherName'));
    }

    @IsTest
    static void panWrongDocument() {
        DocumentTextParser.ParseResult r = DocumentOcrController.parseDocumentText(
            DocumentTextParser.PAN,
            'Unique Identification Authority of India\nAadhaar - Aam Aadmi ka Adhikar',
            'ocr',
            80
        );
        Assert.isFalse(r.success);
        Assert.areEqual('WRONG_DOCUMENT', r.errorCode);
    }

    @IsTest
    static void resumeFields() {
        Map<String, Object> m = parseOk(DocumentTextParser.RESUME, RESUME_TEXT);
        Assert.areEqual('Priya Verma', m.get('fullName'));
        Assert.areEqual('priya.verma@example.com', m.get('email'));
        Assert.areEqual('+91 98765 43210', m.get('phone'));
        Assert.areEqual('linkedin.com/in/priya-verma-dev', m.get('linkedInUrl'));
        Assert.areEqual(1, ((List<Object>) m.get('otherLinks')).size());
        Assert.areEqual('Pune, Maharashtra', m.get('location'));
        Assert.areEqual(4, m.get('totalExperienceYears'));
        List<Object> skills = (List<Object>) m.get('skills');
        Assert.isTrue(skills.contains('Apex') && skills.contains('LWC') && skills.contains('Agentforce'), String.valueOf(skills));

        List<Object> work = (List<Object>) m.get('workExperience');
        Assert.areEqual(2, work.size(), String.valueOf(work));
        Map<String, Object> job1 = (Map<String, Object>) work[0];
        Assert.areEqual('Senior Salesforce Developer', job1.get('designation'));
        Assert.areEqual('Example Infotech', job1.get('company'));
        Assert.areEqual('Present', job1.get('endDate'));
        Assert.areEqual(2, ((List<Object>) job1.get('responsibilities')).size());
        Map<String, Object> job2 = (Map<String, Object>) work[1];
        Assert.areEqual('ABC Solutions', job2.get('company'));
        Assert.areEqual('Senior Salesforce Developer', m.get('currentDesignation'));

        Map<String, Object> edu = (Map<String, Object>) ((List<Object>) m.get('education'))[0];
        Assert.areEqual('B.Tech', edu.get('degree'));
        Assert.areEqual('Computer Science', edu.get('fieldOfStudy'));
        Assert.areEqual('XYZ Institute of Technology', edu.get('institution'));
        Assert.areEqual('2016', edu.get('startYear'));
        Assert.areEqual('2020', edu.get('endYear'));
        Assert.areEqual('CGPA: 8.2/10', edu.get('grade'));

        Map<String, Object> cert = (Map<String, Object>) ((List<Object>) m.get('certifications'))[0];
        Assert.areEqual('Salesforce', cert.get('issuer'));
        Assert.areEqual('2021', cert.get('year'));

        Map<String, Object> proj = (Map<String, Object>) ((List<Object>) m.get('projects'))[0];
        Assert.areEqual('Document OCR Extractor', proj.get('name'));
        Assert.areEqual(3, ((List<Object>) proj.get('technologies')).size());
        Assert.areEqual(2, ((List<Object>) m.get('languages')).size());
    }

    @IsTest
    static void badInput() {
        Assert.areEqual('INVALID_TYPE', DocumentOcrController.parseDocumentText('Passport', RESUME_TEXT, 'ocr', 90).errorCode);
        Assert.areEqual('UNREADABLE', DocumentOcrController.parseDocumentText(DocumentTextParser.RESUME, '  ', 'ocr', 10).errorCode);
        Assert.areEqual('UNREADABLE', DocumentOcrController.parseDocumentText(DocumentTextParser.RESUME, '%%%% ~~~~ #### ;;;; ////', 'ocr', 10).errorCode);
    }

    @IsTest
    static void saveToRecord() {
        // The field is editable only through the Document_OCR_User permission set.
        // (Assign only if the running user does not have it yet: a duplicate assignment fails.)
        Id permSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Document_OCR_User'].Id;
        if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSetId = :permSetId] == 0) {
            insert new PermissionSetAssignment(AssigneeId = UserInfo.getUserId(), PermissionSetId = permSetId);
        }
        System.runAs(new User(Id = UserInfo.getUserId())) {
            saveAs();
        }
    }

    private static void saveAs() {
        Contact c = new Contact(LastName = 'OCR Test');
        insert c;
        String json = DocumentOcrController.parseDocumentText(DocumentTextParser.PAN, PAN_TEXT, 'ocr', 95).json;
        String msg = DocumentOcrController.saveToRecord(c.Id, 'Extracted_Document_JSON__c', json);
        Assert.isTrue(msg.startsWith('Saved'));
        Assert.areEqual(json, [SELECT Extracted_Document_JSON__c FROM Contact WHERE Id = :c.Id].Extracted_Document_JSON__c);

        for (List<String> bad : new List<List<String>>{
            new List<String>{ 'No_Such_Field__c', '{}' },
            new List<String>{ 'LastName', '{}' },
            new List<String>{ 'Extracted_Document_JSON__c', '{not json' }
        }) {
            try {
                DocumentOcrController.saveToRecord(c.Id, bad[0], bad[1]);
                Assert.fail('Expected an error for ' + bad);
            } catch (AuraHandledException e) {
                Assert.isNotNull(e.getMessage());
            }
        }
    }

    @IsTest
    static void saveErrors() {
        Contact c = new Contact(LastName = 'OCR Errors');
        insert c;
        String tooLong = '{"a":"' + 'x'.repeat(33000) + '"}'; // Contact.Description holds 32,000
        List<List<Object>> cases = new List<List<Object>>{
            new List<Object>{ null, 'Description', '{}' },
            new List<Object>{ c.Id, 'Description', tooLong }
        };
        for (List<Object> cs : cases) {
            try {
                DocumentOcrController.saveToRecord((Id) cs[0], (String) cs[1], (String) cs[2]);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isNotNull(e.getMessage());
            }
        }
        // Deleted record -> DML error is turned into a readable message.
        delete c;
        try {
            DocumentOcrController.saveToRecord(c.Id, 'Description', '{}');
            Assert.fail('Expected an error');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e.getMessage());
        }
    }

    /** Canva-style PDF: stored order lists all headings first; visual order is correct. */
    @IsTest
    static void resumeBestOfTwoTextOrders() {
        String visual = String.join(
            new List<String>{
                'Anita Rao',
                '+91-9000000000   anita.rao@gmail. com   https://www.linkedin.com/in/anita-',
                'SUMMARY',
                'Analyst with good Excel skills.',
                'EDUCATION',
                'Sample University   Aug. 2023 – June. 2025',
                'Master of Computer Application   Pune/Maharashtra',
                'TECHNICAL SKILLS',
                'Database & Reporting: SQL, Power BI.',
                'WORK EXPERIENCE',
                'Example Tech Works',
                'Technical Specialist (April 2025 – Oct 2025)',
                '• Training: Completed enterprise training,',
                'and system customization.',
                'PROJECTS',
                'Voice Case Updater – Custom Component',
                'Developed a voice-enabled component for hands-free case management',
                'Tech: Html, JavaScript',
                'CERTIFICATION',
                '● Python Foundation'
            },
            '\n'
        );
        String stored = 'Anita Rao\nPROJECTS\nCERTIFICATION\nWORK EXPERIENCE\nTECHNICAL SKILLS\nSUMMARY\nEDUCATION\n' +
            'Master of Computer Application\nPython Foundation\nExample Tech Works\nTechnical Specialist (April 2025 - Oct 2025)';

        DocumentTextParser.ParseResult r = DocumentOcrController.parseDocumentTextBest(DocumentTextParser.RESUME, stored, visual, 'pdf-text', null);
        Assert.isTrue(r.success, r.message);
        Map<String, Object> m = (Map<String, Object>) JSON.deserializeUntyped(r.json);
        Assert.areEqual('anita.rao@gmail.com', m.get('email'));
        Assert.areEqual('Technical Specialist', m.get('currentDesignation'));
        Assert.areEqual('Example Tech Works', m.get('currentCompany'));
        Map<String, Object> edu = (Map<String, Object>) ((List<Object>) m.get('education'))[0];
        Assert.areEqual('Master of Computer Application', edu.get('degree'));
        Assert.areEqual('Sample University', edu.get('institution'));
        Assert.areEqual('2023', edu.get('startYear'));
        Assert.areEqual('2025', edu.get('endYear'));
        List<Object> projects = (List<Object>) m.get('projects');
        Assert.areEqual(1, projects.size(), String.valueOf(projects));
        Assert.areEqual(2, ((List<Object>) ((Map<String, Object>) projects[0]).get('technologies')).size());
        Assert.isTrue(String.join(r.warnings, ' ').contains('LinkedIn'), String.valueOf(r.warnings));
    }

    @IsTest
    static void utils() {
        Assert.isTrue(OcrTextUtils.verhoeffValid('234567890124'));
        Assert.isFalse(OcrTextUtils.verhoeffValid('234567890125'));
        Assert.areEqual('05/01/1990', OcrTextUtils.normalizeDate('born 5-1-1990'));
        Assert.isNull(OcrTextUtils.normalizeDate('45/13/1990'));
        Assert.isFalse(OcrTextUtils.isNameLine('GOVERNMENT OF INDIA'));
        Assert.isTrue(OcrTextUtils.isNameLine('Anita Rao'));
    }
}
