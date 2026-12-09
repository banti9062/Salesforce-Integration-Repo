/**
 * DocumentOcrController
 * ---------------------
 * The two Apex methods the LWC "documentOcrExtractor" calls.
 *
 *  parseDocumentText(...) : text from the browser OCR -> structured JSON (see DocumentTextParser
 *                           for the full step-by-step process). Reads/writes nothing in the database.
 *
 *  saveToRecord(...)      : writes the JSON into a Long Text Area field of the current record.
 *     Step 1. Find the object from the record Id (Contact, Lead, any custom object...).
 *     Step 2. Check the field exists, is a Long/Text Area field and the user may edit it.
 *     Step 3. Check the text is valid JSON and fits the field length.
 *     Step 4. Update in USER mode: the user's own record access and field security apply,
 *             so this component cannot be used to edit a record the user cannot edit.
 */
public with sharing class DocumentOcrController {
    @AuraEnabled
    public static DocumentTextParser.ParseResult parseDocumentText(
        String documentType,
        String text,
        String method,
        Decimal confidence
    ) {
        return parseDocumentTextBest(documentType, text, null, method, confidence);
    }

    /** Same as parseDocumentText, but also tries the PDF's second text order (altText) and keeps the better result. */
    @AuraEnabled
    public static DocumentTextParser.ParseResult parseDocumentTextBest(
        String documentType,
        String text,
        String altText,
        String method,
        Decimal confidence
    ) {
        try {
            return DocumentTextParser.parseBest(documentType, text, altText, method, confidence);
        } catch (Exception e) {
            DocumentTextParser.ParseResult r = new DocumentTextParser.ParseResult();
            r.errorCode = 'PARSE_ERROR';
            r.message = 'Could not parse the document text: ' + e.getMessage();
            return r;
        }
    }

    @AuraEnabled
    public static String saveToRecord(Id recordId, String fieldApiName, String jsonText) {
        if (recordId == null || String.isBlank(fieldApiName) || String.isBlank(jsonText)) {
            throw new AuraHandledException('Record, field and JSON are all required.');
        }

        // Step 1: object of the record.
        Schema.SObjectType objType = recordId.getSObjectType();
        Schema.DescribeSObjectResult objDescribe = objType.getDescribe();

        // Step 2: field checks.
        Schema.SObjectField field = objDescribe.fields.getMap().get(fieldApiName.trim().toLowerCase());
        if (field == null) {
            throw new AuraHandledException(
                'Field ' + fieldApiName + ' does not exist on ' + objDescribe.getLabel() + '. Create it (Long Text Area) or change the component setting.'
            );
        }
        Schema.DescribeFieldResult fd = field.getDescribe();
        if (fd.getType() != Schema.DisplayType.TEXTAREA) {
            throw new AuraHandledException('Field ' + fd.getLabel() + ' must be a Long Text Area field.');
        }
        if (!fd.isUpdateable()) {
            throw new AuraHandledException('You do not have permission to edit the field ' + fd.getLabel() + '.');
        }

        // Step 3: JSON + length checks.
        try {
            JSON.deserializeUntyped(jsonText);
        } catch (Exception e) {
            throw new AuraHandledException('The text is not valid JSON: ' + e.getMessage());
        }
        if (jsonText.length() > fd.getLength()) {
            throw new AuraHandledException(
                'The JSON has ' + jsonText.length() + ' characters but the field holds only ' + fd.getLength() + '.'
            );
        }

        // Step 4: update in user mode.
        SObject rec = objType.newSObject(recordId);
        rec.put(fd.getName(), jsonText);
        try {
            Database.update(rec, AccessLevel.USER_MODE);
        } catch (DmlException e) {
            throw new AuraHandledException(e.getDmlMessage(0));
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
        return 'Saved to ' + fd.getLabel() + '.';
    }
}
