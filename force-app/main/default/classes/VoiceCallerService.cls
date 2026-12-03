/**
 * Caller-scoped CRM logic for the Voice CRM Agent (phone calls).
 *
 * 1. identify(): the caller says their name or phone number. We look for one
 *    matching Account. On a match we store a Voice_Caller_Session__c with a
 *    random token and give the token to the agent.
 * 2. Every other method needs that token. The token decides the Account, so
 *    the caller can only:
 *      - create an Account (Parent Account = caller's Account),
 *        a Contact or an Opportunity (Account = caller's Account)
 *      - find, count, update and delete Contacts and Opportunities
 *        that belong to the caller's Account.
 *    These rules live here in Apex, so a caller cannot talk the AI past them.
 *
 * All queries and DML run in USER_MODE (the agent's running user's sharing,
 * object and field permissions still apply).
 */
public with sharing class VoiceCallerService {

    public class CallerException extends Exception {}

    @TestVisible private static final Integer SESSION_MINUTES = 60;
    private static final Integer MAX_LIST = 20;
    private static final Integer MAX_SPOKEN = 10;

    /** Fields a caller may set, per object. */
    @TestVisible
    private static final Map<String, Set<String>> ALLOWED_FIELDS = new Map<String, Set<String>>{
        'Account' => new Set<String>{ 'Name', 'Phone', 'Industry', 'Website', 'Description' },
        'Contact' => new Set<String>{ 'FirstName', 'LastName', 'Email', 'Phone', 'Title', 'Description' },
        'Opportunity' => new Set<String>{ 'Name', 'StageName', 'CloseDate', 'Amount', 'Description' }
    };
    private static final Map<String, List<String>> REQUIRED_FIELDS = new Map<String, List<String>>{
        'Account' => new List<String>{ 'Name' },
        'Contact' => new List<String>{ 'LastName' },
        'Opportunity' => new List<String>{ 'Name', 'StageName', 'CloseDate' }
    };
    private static final Map<String, String> SPOKEN_FIELD = new Map<String, String>{
        'Name' => 'name', 'LastName' => 'last name', 'StageName' => 'stage', 'CloseDate' => 'close date'
    };
    /** Objects the caller can find, update and delete (always under their Account). */
    private static final Set<String> CHILD_OBJECTS = new Set<String>{ 'Contact', 'Opportunity' };

    // ================================================================ identify

    public class IdentifyResult {
        public String status;        // identified | need_phone | not_found
        public String sessionToken;
        public String accountName;
        public String message;
    }

    public static IdentifyResult identify(String nameOrPhone, String phone) {
        IdentifyResult res = new IdentifyResult();
        String first = nameOrPhone == null ? '' : nameOrPhone.trim();
        String phoneDigits = digits(phone);
        if (digits(first).length() >= 7) {
            // The caller gave a phone number, maybe inside a sentence ("my number is 98765 43210").
            phoneDigits = digits(first);
        }
        String name = cleanName(first);
        if (String.isBlank(name) && phoneDigits.length() < 7) {
            res.status = 'not_found';
            res.message = 'Please tell me your name or your phone number.';
            return res;
        }

        List<Account> candidates = String.isNotBlank(name) ? searchByName(name) : searchByPhone(phoneDigits);
        if (String.isNotBlank(name) && phoneDigits.length() >= 7) {
            candidates = filterByPhone(candidates, phoneDigits);
        }

        if (candidates.isEmpty()) {
            res.status = 'not_found';
            res.message = String.isNotBlank(name) && phoneDigits.length() >= 7
                ? 'I could not find an account with that name and phone number. Please check and tell me again.'
                : 'I could not find your account. Please tell me your name or phone number again.';
        } else if (candidates.size() > 1) {
            res.status = 'need_phone';
            res.message = phoneDigits.length() >= 7
                ? 'More than one account has that phone number. Please tell me your full company name.'
                : 'I found more than one account with that name. Can I know your phone number so I can identify you?';
        } else {
            Account acc = candidates[0];
            Voice_Caller_Session__c s = new Voice_Caller_Session__c(
                Account__c = acc.Id,
                Token__c = EncodingUtil.convertToHex(Crypto.generateAesKey(128)),
                Expires_At__c = System.now().addMinutes(SESSION_MINUTES),
                Caller_Input__c = (first + (String.isBlank(phone) ? '' : ' / ' + phone)).left(255)
            );
            Database.insert(s, AccessLevel.USER_MODE);
            res.status = 'identified';
            res.sessionToken = s.Token__c;
            res.accountName = acc.Name;
            res.message = 'Welcome ' + acc.Name + '! What would you like to do?';
        }
        return res;
    }

    /**
     * SOSL finds words in any order, but Salesforce indexes new records for
     * search a few minutes after they are saved. If SOSL finds nothing, fall
     * back to SOQL so a brand-new Account can still be identified.
     */
    private static List<Account> searchByName(String name) {
        String sosl = 'FIND \'' + escapeSosl(name) + '\' IN NAME FIELDS RETURNING Account(Id, Name, Phone ORDER BY Name LIMIT 50) WITH USER_MODE';
        List<Account> found = toAccounts(Search.query(sosl)[0]);
        if (found.isEmpty()) {
            String pattern = '%' + name.trim() + '%';
            found = [SELECT Id, Name, Phone FROM Account WHERE Name LIKE :pattern WITH USER_MODE ORDER BY Name LIMIT 50];
        }
        return found;
    }

    private static List<Account> searchByPhone(String phoneDigits) {
        String sosl = 'FIND \'' + escapeSosl(lastDigits(phoneDigits)) + '\' IN PHONE FIELDS RETURNING Account(Id, Name, Phone LIMIT 50) WITH USER_MODE';
        List<Account> found = filterByPhone(toAccounts(Search.query(sosl)[0]), phoneDigits);
        if (found.isEmpty()) {
            // Phones are stored in many formats, but they all end with the same last 4 digits.
            String pattern = '%' + phoneDigits.right(4);
            found = filterByPhone([SELECT Id, Name, Phone FROM Account WHERE Phone LIKE :pattern WITH USER_MODE LIMIT 200], phoneDigits);
        }
        return found;
    }

    private static List<Account> toAccounts(List<SObject> rows) {
        List<Account> out = new List<Account>();
        for (SObject r : rows) {
            out.add((Account) r);
        }
        return out;
    }

    /** Keeps accounts whose phone ends with the same last 10 digits. */
    private static List<Account> filterByPhone(List<Account> accounts, String phoneDigits) {
        List<Account> kept = new List<Account>();
        String wanted = lastDigits(phoneDigits);
        for (Account a : accounts) {
            if (String.isNotBlank(a.Phone) && lastDigits(digits(a.Phone)) == wanted) {
                kept.add(a);
            }
        }
        return kept;
    }

    // ================================================================ session

    public class Caller {
        public Id accountId;
        public String accountName;
    }

    public static Caller resolve(String token) {
        if (String.isBlank(token)) {
            throw new CallerException('Please tell me your name or phone number first, so I can identify you.');
        }
        Datetime now = System.now();
        List<Voice_Caller_Session__c> rows = [
            SELECT Account__c, Account__r.Name
            FROM Voice_Caller_Session__c
            WHERE Token__c = :token.trim() AND Expires_At__c > :now AND Account__c != null
            WITH USER_MODE
            LIMIT 1
        ];
        if (rows.isEmpty()) {
            throw new CallerException('I need to identify you again. Please tell me your name or phone number.');
        }
        Caller c = new Caller();
        c.accountId = rows[0].Account__c;
        c.accountName = rows[0].Account__r.Name;
        return c;
    }

    // ================================================================ find / count

    public class FindResult {
        public Boolean success = false;
        public Integer totalCount = 0;
        public List<SObject> records = new List<SObject>();
        public String message;
    }

    /** Lists (and counts) the caller's Contacts or Opportunities, optionally filtered by name. */
    public static FindResult find(String token, String objectName, String searchText) {
        FindResult res = new FindResult();
        Caller c = resolve(token);
        String obj = childObject(objectName);
        Id accId = c.accountId;
        String pattern = '%' + (searchText == null ? '' : searchText.trim()) + '%';
        Boolean filtered = String.isNotBlank(searchText);

        String filter = ' WHERE AccountId = :accId' + (filtered ? ' AND Name LIKE :pattern' : '');
        String extra = obj == 'Contact' ? 'Phone, Email, Title' : 'StageName, Amount, CloseDate';
        Map<String, Object> binds = new Map<String, Object>{ 'accId' => accId, 'pattern' => pattern };
        res.totalCount = Database.countQueryWithBinds('SELECT COUNT() FROM ' + obj + filter, binds, AccessLevel.USER_MODE);
        res.records = Database.queryWithBinds(
            'SELECT Id, Name, ' + extra + ' FROM ' + obj + filter + ' ORDER BY Name LIMIT ' + MAX_LIST,
            binds, AccessLevel.USER_MODE);
        res.success = true;

        String noun = noun(obj, res.totalCount);
        if (res.totalCount == 0) {
            res.message = filtered
                ? 'You have no ' + noun + ' named ' + searchText.trim() + '.'
                : 'You have no ' + noun + ' yet.';
        } else {
            res.message = 'You have ' + res.totalCount + ' ' + (filtered ? noun + ' matching ' + searchText.trim() : noun)
                + ': ' + spokenList(res.records, res.totalCount) + '.';
        }
        return res;
    }

    // ================================================================ create

    public class SaveResult {
        public Boolean success = false;
        public Id recordId;
        public Boolean needsClarification = false;
        public String missingFields;
        public String message;
    }

    public static SaveResult create(String token, String objectName, String fieldValuesJson) {
        SaveResult res = new SaveResult();
        Caller c = resolve(token);
        String obj = anyObject(objectName);
        Map<String, Object> fields = parseFields(obj, fieldValuesJson, true);

        List<String> missing = new List<String>();
        for (String f : REQUIRED_FIELDS.get(obj)) {
            if (!fields.containsKey(f) || String.isBlank(String.valueOf(fields.get(f)))) {
                missing.add(f);
            }
        }
        if (!missing.isEmpty()) {
            List<String> spoken = new List<String>();
            for (String f : missing) {
                spoken.add(SPOKEN_FIELD.containsKey(f) ? SPOKEN_FIELD.get(f) : f);
            }
            res.missingFields = String.join(missing, ',');
            res.message = 'To create the ' + obj.toLowerCase() + ' I still need the ' + joinSpoken(spoken) + '. What is the ' + spoken[0] + '?';
            return res;
        }

        SObject rec = Schema.getGlobalDescribe().get(obj).newSObject();
        applyFields(rec, obj, fields);
        if (obj == 'Account') {
            rec.put('ParentId', c.accountId);
        } else {
            rec.put('AccountId', c.accountId);
        }
        Database.insert(rec, AccessLevel.USER_MODE);
        res.success = true;
        res.recordId = rec.Id;
        String name = obj == 'Contact'
            ? ((fields.get('FirstName') == null ? '' : String.valueOf(fields.get('FirstName')) + ' ') + String.valueOf(fields.get('LastName'))).trim()
            : String.valueOf(fields.get('Name'));
        res.message = obj == 'Account'
            ? 'Account ' + name + ' is created under ' + c.accountName + '.'
            : obj + ' ' + name + ' is created for ' + c.accountName + '.';
        return res;
    }

    // ================================================================ update / delete

    public static SaveResult updateRecord(String token, String objectName, String recordId, String searchText, String fieldValuesJson) {
        SaveResult res = new SaveResult();
        Caller c = resolve(token);
        String obj = childObject(objectName);
        Map<String, Object> fields = parseFields(obj, fieldValuesJson, false);

        SObject target = pickRecord(c, obj, recordId, searchText, res);
        if (target == null) {
            return res;
        }
        SObject rec = target.getSObjectType().newSObject(target.Id);
        applyFields(rec, obj, fields);
        Database.update(rec, AccessLevel.USER_MODE);
        res.success = true;
        res.recordId = target.Id;
        res.message = obj + ' ' + target.get('Name') + ' is updated.';
        return res;
    }

    public static SaveResult deleteRecord(String token, String objectName, String recordId, String searchText) {
        SaveResult res = new SaveResult();
        Caller c = resolve(token);
        String obj = childObject(objectName);

        SObject target = pickRecord(c, obj, recordId, searchText, res);
        if (target == null) {
            return res;
        }
        Database.delete(target, AccessLevel.USER_MODE);
        res.success = true;
        res.recordId = target.Id;
        res.message = obj + ' ' + target.get('Name') + ' is deleted.';
        return res;
    }

    /**
     * Finds exactly one Contact/Opportunity under the caller's Account, by Id or by name.
     * Returns null and fills res (needsClarification + options) when it cannot pick one.
     */
    private static SObject pickRecord(Caller c, String obj, String recordId, String searchText, SaveResult res) {
        Id accId = c.accountId;
        if (String.isNotBlank(recordId)) {
            Id rid;
            try {
                rid = Id.valueOf(recordId.trim());
            } catch (Exception e) {
                throw new CallerException('That record id is not valid.');
            }
            List<SObject> rows = Database.queryWithBinds(
                'SELECT Id, Name FROM ' + obj + ' WHERE Id = :rid AND AccountId = :accId LIMIT 1',
                new Map<String, Object>{ 'rid' => rid, 'accId' => accId }, AccessLevel.USER_MODE);
            if (rows.isEmpty()) {
                throw new CallerException('I can only change ' + noun(obj, 2) + ' that belong to ' + c.accountName + '.');
            }
            return rows[0];
        }
        if (String.isBlank(searchText)) {
            res.needsClarification = true;
            res.message = 'Which ' + obj.toLowerCase() + ' do you mean?';
            return null;
        }
        String text = searchText.trim();
        List<SObject> rows = Database.queryWithBinds(
            'SELECT Id, Name FROM ' + obj + ' WHERE AccountId = :accId AND Name LIKE :pattern ORDER BY Name LIMIT ' + MAX_LIST,
            new Map<String, Object>{ 'accId' => accId, 'pattern' => '%' + text + '%' }, AccessLevel.USER_MODE);
        if (rows.isEmpty()) {
            res.needsClarification = true;
            res.message = 'You have no ' + noun(obj, 1) + ' named ' + text + '.';
            return null;
        }
        if (rows.size() == 1) {
            return rows[0];
        }
        for (SObject r : rows) {
            if (String.valueOf(r.get('Name')).equalsIgnoreCase(text)) {
                return r;
            }
        }
        res.needsClarification = true;
        res.message = 'I found ' + rows.size() + ' ' + noun(obj, rows.size()) + ': ' + spokenList(rows, rows.size()) + '. Which one do you mean?';
        return null;
    }

    // ================================================================ helpers

    private static String anyObject(String objectName) {
        String n = normalize(objectName);
        if (!ALLOWED_FIELDS.containsKey(n)) {
            throw new CallerException('I can create accounts, contacts and opportunities.');
        }
        return n;
    }

    private static String childObject(String objectName) {
        String n = normalize(objectName);
        if (!CHILD_OBJECTS.contains(n)) {
            throw new CallerException('I can only look up, update or delete your contacts and opportunities.');
        }
        return n;
    }

    private static String normalize(String objectName) {
        String s = objectName == null ? '' : objectName.trim().toLowerCase();
        if (s.startsWith('contact')) return 'Contact';
        if (s.startsWith('opportunit')) return 'Opportunity';
        if (s.startsWith('account')) return 'Account';
        return objectName;
    }

    /** Parses the JSON, keeps only allowed fields (case-insensitive) and splits Contact "Name". */
    @TestVisible
    private static Map<String, Object> parseFields(String obj, String fieldValuesJson, Boolean isCreate) {
        Map<String, Object> raw = new Map<String, Object>();
        if (String.isNotBlank(fieldValuesJson)) {
            Object parsed;
            try {
                parsed = JSON.deserializeUntyped(fieldValuesJson);
            } catch (JSONException e) {
                throw new CallerException('Field values must be a JSON object, for example {"LastName":"Shah"}.');
            }
            if (!(parsed instanceof Map<String, Object>)) {
                throw new CallerException('Field values must be a JSON object, for example {"LastName":"Shah"}.');
            }
            raw = (Map<String, Object>) parsed;
        }
        Map<String, Object> fields = new Map<String, Object>();
        List<String> denied = new List<String>();
        for (String key : raw.keySet()) {
            Object value = raw.get(key);
            if (obj == 'Contact' && key.equalsIgnoreCase('Name') && value != null) {
                String full = String.valueOf(value).trim();
                Integer sp = full.lastIndexOf(' ');
                if (sp > 0) {
                    fields.put('FirstName', full.left(sp).trim());
                    fields.put('LastName', full.substring(sp + 1).trim());
                } else {
                    fields.put('LastName', full);
                }
                continue;
            }
            String canonical;
            for (String allowed : ALLOWED_FIELDS.get(obj)) {
                if (allowed.equalsIgnoreCase(key)) {
                    canonical = allowed;
                }
            }
            if (canonical == null) {
                denied.add(key);
            } else {
                fields.put(canonical, value);
            }
        }
        if (!denied.isEmpty()) {
            throw new CallerException('I cannot set ' + String.join(denied, ', ') + ' on a ' + obj.toLowerCase()
                + '. I can set: ' + String.join(new List<String>(ALLOWED_FIELDS.get(obj)), ', ') + '.');
        }
        if (!isCreate && fields.isEmpty()) {
            throw new CallerException('What would you like to change?');
        }
        try {
            return VoiceAgentExecutorAdapter.normalizePicklists(obj, fields);
        } catch (VoiceBotConfig.VoiceBotException e) {
            throw new CallerException(e.getMessage());
        }
    }

    /** Puts values on the record, converting dates and numbers. */
    private static void applyFields(SObject rec, String obj, Map<String, Object> fields) {
        Map<String, Schema.SObjectField> fieldMap = rec.getSObjectType().getDescribe().fields.getMap();
        for (String key : fields.keySet()) {
            Object value = fields.get(key);
            Schema.DescribeFieldResult fd = fieldMap.get(key.toLowerCase()).getDescribe();
            if (value == null || String.isBlank(String.valueOf(value))) {
                rec.put(key, null);
                continue;
            }
            String text = String.valueOf(value).trim();
            Schema.DisplayType t = fd.getType();
            try {
                if (t == Schema.DisplayType.DATE) {
                    rec.put(key, Date.valueOf(text.left(10)));
                } else if (t == Schema.DisplayType.CURRENCY || t == Schema.DisplayType.DOUBLE || t == Schema.DisplayType.PERCENT) {
                    rec.put(key, Decimal.valueOf(text.replaceAll('[^0-9.\\-]', '')));
                } else {
                    rec.put(key, text);
                }
            } catch (Exception e) {
                throw new CallerException('"' + text + '" is not a valid ' + fd.getLabel().toLowerCase()
                    + (t == Schema.DisplayType.DATE ? '. Please say a date, for example 31 December 2026.' : '.'));
            }
        }
    }

    private static String noun(String obj, Integer n) {
        String base = obj == 'Opportunity' ? (n == 1 ? 'opportunity' : 'opportunities') : (n == 1 ? 'contact' : 'contacts');
        return base;
    }

    private static String spokenList(List<SObject> rows, Integer total) {
        List<String> names = new List<String>();
        for (Integer i = 0; i < rows.size() && i < MAX_SPOKEN; i++) {
            names.add(String.valueOf(rows[i].get('Name')));
        }
        String s = joinSpoken(names);
        if (total > names.size()) {
            s += ', and ' + (total - names.size()) + ' more';
        }
        return s;
    }

    private static String joinSpoken(List<String> items) {
        if (items.size() <= 1) {
            return items.isEmpty() ? '' : items[0];
        }
        List<String> head = new List<String>();
        for (Integer i = 0; i < items.size() - 1; i++) {
            head.add(items[i]);
        }
        return String.join(head, ', ') + ' and ' + items[items.size() - 1];
    }

    /** Strips digits and filler such as "my name is" / "my phone number is", leaving the name. */
    @TestVisible
    private static String cleanName(String s) {
        String t = (s == null ? '' : s).toLowerCase().replaceAll('[^a-z&.\' ]', ' ').replaceAll('\\s+', ' ');
        for (String filler : new List<String>{
                'my phone number is', 'my mobile number is', 'my number is', 'phone number', 'mobile number', 'number is',
                'my company name is', 'company name is', 'my company is', 'my name is', 'name is',
                'this is', 'i am calling from', 'calling from', 'i am', 'i\'m', 'it is', 'it\'s',
                'hello', 'hi', 'hey', 'good morning', 'good afternoon', 'good evening', 'from' }) {
            t = (' ' + t + ' ').replace(' ' + filler + ' ', ' ');
        }
        t = t.replaceAll('[^a-z0-9& .\']', ' ').replaceAll('\\s+', ' ').trim();
        if (t.length() < 2) {
            return '';
        }
        // Keep the caller's capitalisation from the original text where possible.
        Integer idx = s.toLowerCase().indexOf(t);
        return idx >= 0 ? s.substring(idx, idx + t.length()) : t;
    }

    @TestVisible
    private static String digits(String s) {
        return s == null ? '' : s.replaceAll('[^0-9]', '');
    }

    private static String lastDigits(String d) {
        return d.length() > 10 ? d.right(10) : d;
    }

    private static String escapeSosl(String text) {
        String s = text == null ? '' : text.trim();
        String out = '';
        for (Integer i = 0; i < s.length(); i++) {
            String ch = s.substring(i, i + 1);
            if ('?&|!{}[]()^~*:\\"\'+-'.contains(ch)) {
                out += '\\';
            }
            out += ch;
        }
        return out;
    }
}
