/**
 * Validates the AI's JSON command against a whitelist and runs it safely.
 *  - create / read  -> executed immediately
 *  - update / delete -> only prepared; executed after the user replies YES
 *
 * The AI never writes SOQL. Object and field names must be in ALLOWED,
 * and all values are passed as bind variables.
 */
public without sharing class VoiceCommandExecutor {

    // Objects and fields that can be used by voice. Add more here.
    public static final Map<String, List<String>> ALLOWED = new Map<String, List<String>>{
        'Lead'        => new List<String>{ 'Name', 'FirstName', 'LastName', 'Company', 'Email', 'Phone', 'Status', 'LeadSource', 'Description' },
        'Contact'     => new List<String>{ 'Name', 'FirstName', 'LastName', 'Email', 'Phone', 'Title', 'Description' },
        'Account'     => new List<String>{ 'Name', 'Phone', 'Industry', 'Website', 'Description' },
        'Opportunity' => new List<String>{ 'Name', 'StageName', 'CloseDate', 'Amount', 'Description' }
    };

    // Fields shown in a read when the user does not ask for specific ones
    private static final Map<String, List<String>> DEFAULT_READ = new Map<String, List<String>>{
        'Lead'        => new List<String>{ 'Company', 'Status', 'Phone', 'Email' },
        'Contact'     => new List<String>{ 'Email', 'Phone', 'Title' },
        'Account'     => new List<String>{ 'Phone', 'Industry' },
        'Opportunity' => new List<String>{ 'StageName', 'Amount', 'CloseDate' }
    };

    private static final Integer READ_LIMIT = 5;
    public static final Integer CONFIRM_WINDOW_MINUTES = 10;

    private static Map<String, Map<String, Schema.SObjectField>> fieldMapCache = new Map<String, Map<String, Schema.SObjectField>>();

    public class Result {
        public String status;   // 'Done' or 'Pending Confirmation'
        public String message;
        public String recordId;
        public Result(String status, String message, String recordId) {
            this.status = status;
            this.message = message;
            this.recordId = recordId;
        }
    }

    // ---------------------------------------------------------------- entry points

    public static Result run(String commandJson) {
        Map<String, Object> cmd = parse(commandJson);
        String action = lower(cmd.get('action'));

        if (String.isBlank(action) || action == 'unknown') {
            String reply = str(cmd.get('reply'));
            return new Result('Done', '🤔 ' + (String.isBlank(reply) ? 'Sorry, I did not understand. Please try again.' : reply), null);
        }

        String obj = canonicalObject(str(cmd.get('object')));
        Map<String, Object> match = asMap(cmd.get('match'));
        Map<String, Object> fields = asMap(cmd.get('fields'));

        if (action == 'create') {
            return doCreate(obj, fields);
        }
        if (action == 'read') {
            return doRead(obj, match, asList(cmd.get('returnFields')));
        }
        if (action == 'update' || action == 'delete') {
            return prepareChange(action, obj, match, fields);
        }
        throw ex('Unsupported action: ' + action);
    }

    /** Called after the user replied YES to a pending update/delete. */
    public static String executeConfirmed(String commandJson, String targetId) {
        Map<String, Object> cmd = parse(commandJson);
        String action = lower(cmd.get('action'));
        String obj = canonicalObject(str(cmd.get('object')));
        Id recId = Id.valueOf(targetId);
        if (recId.getSObjectType() != Schema.getGlobalDescribe().get(obj)) {
            throw ex('Stored record does not match object ' + obj + '.');
        }

        if (action == 'update') {
            SObject rec = recId.getSObjectType().newSObject(recId);
            applyFields(rec, obj, asMap(cmd.get('fields')));
            update rec;
            return '✅ ' + obj + ' updated.\n' + link(recId);
        }
        if (action == 'delete') {
            Database.delete(recId);
            return '🗑️ ' + obj + ' deleted. You can restore it from the Recycle Bin.';
        }
        throw ex('Nothing to confirm.');
    }

    /** Text block describing the whitelist, injected into the AI system prompt. */
    public static String schemaForPrompt() {
        List<String> lines = new List<String>();
        for (String obj : ALLOWED.keySet()) {
            Map<String, Schema.SObjectField> fmap = fieldMap(obj);
            List<String> parts = new List<String>();
            for (String f : ALLOWED.get(obj)) {
                Schema.DescribeFieldResult d = fmap.get(f).getDescribe();
                String p = f + ' (' + String.valueOf(d.getType()).toLowerCase();
                if (isPersonName(obj, f)) {
                    p += ', full name, use only in match';
                } else if (!d.isNillable() && !d.isDefaultedOnCreate()) {
                    p += ', required on create';
                }
                if (d.getType() == Schema.DisplayType.PICKLIST) {
                    List<String> vals = new List<String>();
                    for (Schema.PicklistEntry pe : d.getPicklistValues()) {
                        if (pe.isActive()) {
                            vals.add(pe.getValue());
                        }
                    }
                    p += ': ' + String.join(vals, ' | ');
                }
                parts.add(p + ')');
            }
            lines.add('- ' + obj + ': ' + String.join(parts, '; '));
        }
        return String.join(lines, '\n');
    }

    // ---------------------------------------------------------------- actions

    private static Result doCreate(String obj, Map<String, Object> fields) {
        if (fields.isEmpty()) {
            throw ex('No values were given for the new ' + obj + '.');
        }
        SObject rec = Schema.getGlobalDescribe().get(obj).newSObject();
        applyFields(rec, obj, fields);
        Id ownerId = VoiceBotConfig.defaultOwnerId();
        if (ownerId != null) {
            rec.put('OwnerId', ownerId);
        }
        insert rec;

        SObject saved = Database.queryWithBinds(
            'SELECT Id, Name FROM ' + obj + ' WHERE Id = :recId',
            new Map<String, Object>{ 'recId' => rec.Id },
            AccessLevel.SYSTEM_MODE
        )[0];
        return new Result('Done', '✅ ' + obj + ' created: ' + saved.get('Name') + '\n' + link(rec.Id), String.valueOf(rec.Id));
    }

    private static Result doRead(String obj, Map<String, Object> match, List<Object> returnFields) {
        List<String> show = new List<String>();
        for (Object o : returnFields) {
            String f = canonicalField(obj, String.valueOf(o));
            if (f != 'Name' && !show.contains(f)) {
                show.add(f);
            }
        }
        if (show.isEmpty()) {
            show.addAll(DEFAULT_READ.get(obj));
        }

        List<SObject> rows = findRecords(obj, match, show, READ_LIMIT);
        if (rows.isEmpty()) {
            return new Result('Done', '🔍 No ' + obj + ' found.', null);
        }

        List<String> lines = new List<String>{
            '🔍 Found ' + rows.size() + ' ' + obj + (rows.size() == READ_LIMIT ? ' (showing latest ' + READ_LIMIT + ')' : '') + ':'
        };
        Integer n = 0;
        for (SObject r : rows) {
            n++;
            List<String> parts = new List<String>();
            for (String f : show) {
                Object v = r.get(f);
                parts.add(f + ': ' + (v == null ? '-' : String.valueOf(v)));
            }
            lines.add(String.valueOf(n) + '. ' + r.get('Name') + '\n   ' + String.join(parts, ', '));
        }
        return new Result('Done', String.join(lines, '\n'), null);
    }

    private static Result prepareChange(String action, String obj, Map<String, Object> match, Map<String, Object> fields) {
        if (match.isEmpty()) {
            throw ex('Please say which ' + obj + ' to ' + action + ' (for example its name).');
        }
        if (action == 'update') {
            if (fields.isEmpty()) {
                throw ex('Please say what to change on the ' + obj + '.');
            }
            // Validate names and values now, so errors appear before asking YES
            applyFields(Schema.getGlobalDescribe().get(obj).newSObject(), obj, fields);
        }

        List<SObject> rows = findRecords(obj, match, new List<String>(), 6);
        if (rows.isEmpty()) {
            return new Result('Done', '🔍 No ' + obj + ' matched. Nothing was changed.', null);
        }
        if (rows.size() > 1) {
            List<String> names = new List<String>();
            for (SObject r : rows) {
                names.add('• ' + r.get('Name'));
            }
            return new Result('Done',
                '⚠️ ' + (rows.size() > 5 ? 'More than 5' : String.valueOf(rows.size())) + ' records matched. Please be more specific:\n'
                + String.join(names, '\n'), null);
        }

        SObject target = rows[0];
        String msg = '⚠️ Please confirm:\n';
        if (action == 'update') {
            List<String> changes = new List<String>();
            for (String key : fields.keySet()) {
                changes.add('• ' + canonicalField(obj, key) + ' → ' + fields.get(key));
            }
            msg += 'Update ' + obj + ' "' + target.get('Name') + '"\n' + String.join(changes, '\n');
        } else {
            msg += 'DELETE ' + obj + ' "' + target.get('Name') + '"';
        }
        msg += '\n\nReply YES to confirm or NO to cancel (valid for ' + CONFIRM_WINDOW_MINUTES + ' minutes).';
        return new Result('Pending Confirmation', msg, String.valueOf(target.Id));
    }

    // ---------------------------------------------------------------- helpers

    private static List<SObject> findRecords(String obj, Map<String, Object> match, List<String> extraFields, Integer maxRows) {
        Map<String, Schema.SObjectField> fmap = fieldMap(obj);
        Set<String> selectFields = new Set<String>{ 'Id', 'Name' };
        selectFields.addAll(extraFields);

        List<String> conditions = new List<String>();
        Map<String, Object> binds = new Map<String, Object>();
        Integer i = 0;
        for (String key : match.keySet()) {
            Object raw = match.get(key);
            if (raw == null || String.isBlank(String.valueOf(raw))) {
                continue;
            }
            String f = canonicalField(obj, key);
            Schema.DescribeFieldResult d = fmap.get(f).getDescribe();
            if (!d.isFilterable()) {
                throw ex('Cannot search ' + obj + ' by ' + f + '.');
            }
            String bindName = 'v' + String.valueOf(i++);
            if (isTextLike(d.getType())) {
                conditions.add(f + ' LIKE :' + bindName);
                binds.put(bindName, '%' + String.valueOf(raw).trim() + '%');
            } else {
                conditions.add(f + ' = :' + bindName);
                binds.put(bindName, coerce(d, raw));
            }
        }

        String soql = 'SELECT ' + String.join(new List<String>(selectFields), ', ')
            + ' FROM ' + obj
            + (conditions.isEmpty() ? '' : ' WHERE ' + String.join(conditions, ' AND '))
            + ' ORDER BY LastModifiedDate DESC LIMIT ' + maxRows;
        return Database.queryWithBinds(soql, binds, AccessLevel.SYSTEM_MODE);
    }

    private static void applyFields(SObject rec, String obj, Map<String, Object> fields) {
        Map<String, Schema.SObjectField> fmap = fieldMap(obj);
        for (String key : fields.keySet()) {
            String f = canonicalField(obj, key);
            Object value = fields.get(key);
            if (isPersonName(obj, f)) {
                // "Name" on Lead/Contact is read-only: split into FirstName / LastName
                String full = value == null ? '' : String.valueOf(value).trim();
                Integer idx = full.lastIndexOf(' ');
                if (idx > 0) {
                    rec.put('FirstName', full.left(idx).trim());
                    rec.put('LastName', full.substring(idx + 1).trim());
                } else {
                    rec.put('LastName', full);
                }
                continue;
            }
            rec.put(f, coerce(fmap.get(f).getDescribe(), value));
        }
    }

    private static Object coerce(Schema.DescribeFieldResult d, Object value) {
        if (value == null) {
            return null;
        }
        String s = String.valueOf(value).trim();
        if (s == '') {
            return null;
        }
        try {
            switch on d.getType() {
                when DATE {
                    return Date.valueOf(s.left(10));
                }
                when DATETIME {
                    return (Datetime) JSON.deserialize('"' + s + '"', Datetime.class);
                }
                when CURRENCY, DOUBLE, PERCENT {
                    return Decimal.valueOf(s.replace(',', ''));
                }
                when INTEGER {
                    return Integer.valueOf(s.replace(',', ''));
                }
                when BOOLEAN {
                    return s.equalsIgnoreCase('true') || s.equalsIgnoreCase('yes');
                }
                when else {
                    return s;
                }
            }
        } catch (Exception e) {
            throw ex('Value "' + s + '" is not valid for ' + d.getName() + '.');
        }
    }

    private static Boolean isTextLike(Schema.DisplayType t) {
        return t == Schema.DisplayType.STRING || t == Schema.DisplayType.EMAIL
            || t == Schema.DisplayType.PHONE || t == Schema.DisplayType.URL;
    }

    private static Boolean isPersonName(String obj, String field) {
        return field == 'Name' && (obj == 'Lead' || obj == 'Contact');
    }

    private static String canonicalObject(String name) {
        for (String obj : ALLOWED.keySet()) {
            if (obj.equalsIgnoreCase(name)) {
                return obj;
            }
        }
        throw ex('Object "' + name + '" is not allowed for voice commands.');
    }

    private static String canonicalField(String obj, String name) {
        for (String f : ALLOWED.get(obj)) {
            if (f.equalsIgnoreCase(name)) {
                return f;
            }
        }
        throw ex('Field "' + name + '" is not allowed on ' + obj + '.');
    }

    private static Map<String, Schema.SObjectField> fieldMap(String obj) {
        if (!fieldMapCache.containsKey(obj)) {
            fieldMapCache.put(obj, Schema.getGlobalDescribe().get(obj).getDescribe().fields.getMap());
        }
        return fieldMapCache.get(obj);
    }

    private static Map<String, Object> parse(String commandJson) {
        try {
            return (Map<String, Object>) JSON.deserializeUntyped(commandJson);
        } catch (Exception e) {
            throw ex('I could not understand the AI response. Please try again.');
        }
    }

    private static Map<String, Object> asMap(Object o) {
        return o instanceof Map<String, Object> ? (Map<String, Object>) o : new Map<String, Object>();
    }

    private static List<Object> asList(Object o) {
        return o instanceof List<Object> ? (List<Object>) o : new List<Object>();
    }

    private static String str(Object o) {
        return o == null ? null : String.valueOf(o);
    }

    private static String lower(Object o) {
        return o == null ? null : String.valueOf(o).trim().toLowerCase();
    }

    private static String link(Id recId) {
        return URL.getOrgDomainUrl().toExternalForm() + '/' + recId;
    }

    private static VoiceBotConfig.VoiceBotException ex(String message) {
        return new VoiceBotConfig.VoiceBotException(message);
    }
}
