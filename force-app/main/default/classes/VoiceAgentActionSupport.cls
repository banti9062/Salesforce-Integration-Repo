/**
 * Shared validation and formatting for the Voice CRM Agentforce actions.
 * The executor keeps its own whitelist; this is a second check so a bad
 * request from the agent fails with a clear message before reaching it.
 */
public with sharing class VoiceAgentActionSupport {

    public static final List<String> ALLOWED_OBJECTS =
        new List<String>{ 'Lead', 'Contact', 'Account', 'Opportunity' };

    public class ActionException extends Exception {}

    /** Accepts "lead", "Leads", "LEAD" etc. and returns the API name. */
    public static String normalizeObject(String objectName) {
        if (String.isBlank(objectName)) {
            throw new ActionException('Tell me which object to use: Lead, Contact, Account or Opportunity.');
        }
        String trimmed = objectName.trim();
        for (String allowed : ALLOWED_OBJECTS) {
            if (allowed.equalsIgnoreCase(trimmed) || (allowed + 's').equalsIgnoreCase(trimmed)) {
                return allowed;
            }
        }
        throw new ActionException('"' + trimmed + '" is not supported. I can work with Lead, Contact, Account and Opportunity.');
    }

    /** Parses the field JSON and checks every key is a real field on the object. */
    public static Map<String, Object> parseFields(String fieldValuesJson, String objectName) {
        if (String.isBlank(fieldValuesJson)) {
            throw new ActionException('No field values were given.');
        }
        Object parsed;
        try {
            parsed = JSON.deserializeUntyped(fieldValuesJson);
        } catch (JSONException e) {
            throw new ActionException('Field values must be a JSON object, for example {"LastName":"Shah"}.');
        }
        if (!(parsed instanceof Map<String, Object>)) {
            throw new ActionException('Field values must be a JSON object, for example {"LastName":"Shah"}.');
        }
        Map<String, Object> fields = (Map<String, Object>) parsed;
        if (fields.isEmpty()) {
            throw new ActionException('No field values were given.');
        }

        Map<String, Schema.SObjectField> fieldMap =
            Schema.describeSObjects(new List<String>{ objectName })[0].fields.getMap();
        List<String> unknown = new List<String>();
        for (String fieldName : fields.keySet()) {
            if (!fieldMap.containsKey(fieldName.toLowerCase())) {
                unknown.add(fieldName);
            }
        }
        if (!unknown.isEmpty()) {
            throw new ActionException('Unknown field(s) on ' + objectName + ': ' + String.join(unknown, ', ') + '.');
        }
        return fields;
    }

    /** Checks that a record Id is valid and belongs to the expected object. */
    public static Id checkRecordId(String recordId, String objectName) {
        Id parsedId;
        try {
            parsedId = Id.valueOf(recordId.trim());
        } catch (Exception e) {
            throw new ActionException('"' + recordId + '" is not a valid record Id.');
        }
        if (parsedId.getSObjectType().getDescribe().getName() != objectName) {
            throw new ActionException('Record ' + parsedId + ' is not a ' + objectName + '.');
        }
        return parsedId;
    }

    public static Map<String, Object> newCommand(String action, String objectName) {
        return new Map<String, Object>{ 'action' => action, 'object' => objectName };
    }

    /** "Ravi Shah (00Q...)" style label, safe when Name was not queried. */
    public static String label(SObject rec) {
        Map<String, Object> populated = rec.getPopulatedFieldsAsMap();
        String name = populated.containsKey('Name') ? String.valueOf(populated.get('Name')) : null;
        return (String.isBlank(name) ? 'Unnamed record' : name) + ' (' + rec.Id + ')';
    }

    /** Compact JSON summary of matches for the agent to reason over. */
    public static String summarize(List<SObject> records) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (SObject rec : records) {
            rows.add(rec.getPopulatedFieldsAsMap());
        }
        return JSON.serialize(rows);
    }
}
