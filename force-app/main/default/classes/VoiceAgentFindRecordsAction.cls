/**
 * Agentforce action: find Lead, Contact, Account or Opportunity records
 * by name (or other text) through VoiceCommandExecutor.
 */
public with sharing class VoiceAgentFindRecordsAction {

    private static final Integer DEFAULT_LIMIT = 5;
    private static final Integer MAX_LIMIT = 20;

    public class Request {
        @InvocableVariable(
            label='Object Name'
            description='Which object to search: Lead, Contact, Account or Opportunity.'
            required=true)
        public String objectName;

        @InvocableVariable(
            label='Search Text'
            description='Text to search for, usually a person or company name, for example "Ravi Shah" or "Acme".'
            required=true)
        public String searchText;

        @InvocableVariable(
            label='Max Results'
            description='Maximum number of records to return. Defaults to 5, capped at 20.')
        public Integer maxResults;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the search ran, even when nothing matched.')
        public Boolean success;

        @InvocableVariable(label='Match Count' description='Number of records found.')
        public Integer matchCount;

        @InvocableVariable(label='Records JSON' description='Matching records as JSON, including their Ids.')
        public String recordsJson;

        @InvocableVariable(label='Message' description='Plain-language result to tell the user.')
        public String message;
    }

    @InvocableMethod(
        label='Find CRM Records'
        description='Searches Leads, Contacts, Accounts or Opportunities by name or text and returns matching records with their Ids. Use when the user asks to find, look up or show records, and before updating a record when you do not have its Id.'
        category='Voice CRM Agent')
    public static List<Response> findRecords(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request req : requests) {
            responses.add(handle(req));
        }
        return responses;
    }

    private static Response handle(Request req) {
        Response res = new Response();
        res.success = false;
        res.matchCount = 0;
        try {
            String objectName = VoiceAgentActionSupport.normalizeObject(req.objectName);
            if (String.isBlank(req.searchText) || req.searchText.trim().length() < 2) {
                throw new VoiceAgentActionSupport.ActionException('Give me at least two characters to search for.');
            }
            List<SObject> records = search(objectName, req.searchText.trim(), clampLimit(req.maxResults));

            res.success = true;
            res.matchCount = records.size();
            res.recordsJson = VoiceAgentActionSupport.summarize(records);
            res.message = describe(objectName, req.searchText.trim(), records);
        } catch (VoiceAgentActionSupport.ActionException e) {
            res.message = e.getMessage();
        } catch (Exception e) {
            res.message = 'Search failed: ' + e.getMessage();
        }
        return res;
    }

    /** Also used by the update action to resolve a record from a name. */
    public static List<SObject> search(String objectName, String searchText, Integer maxResults) {
        Map<String, Object> command = VoiceAgentActionSupport.newCommand('find', objectName);
        command.put('searchText', searchText);
        command.put('limit', maxResults);
        VoiceAgentExecutorAdapter.Result result = VoiceAgentExecutorAdapter.run(command);
        if (!result.success) {
            throw new VoiceAgentActionSupport.ActionException(
                String.isNotBlank(result.message) ? result.message : 'Search failed.');
        }
        return result.records;
    }

    /** Records whose Name equals the search text, ignoring case and extra spaces. */
    public static List<SObject> exactNameMatches(List<SObject> records, String searchText) {
        List<SObject> exact = new List<SObject>();
        String wanted = searchText == null ? '' : searchText.normalizeSpace();
        for (SObject rec : records) {
            Object name = rec.getPopulatedFieldsAsMap().get('Name');
            if (name != null && String.valueOf(name).normalizeSpace().equalsIgnoreCase(wanted)) {
                exact.add(rec);
            }
        }
        return exact;
    }

    private static Integer clampLimit(Integer requested) {
        if (requested == null || requested < 1) {
            return DEFAULT_LIMIT;
        }
        return Math.min(requested, MAX_LIMIT);
    }

    private static String describe(String objectName, String searchText, List<SObject> records) {
        if (records.isEmpty()) {
            return 'No ' + objectName + ' records match "' + searchText + '".';
        }
        List<String> labels = new List<String>();
        for (SObject rec : records) {
            labels.add(VoiceAgentActionSupport.label(rec));
        }
        String msg = 'Found ' + records.size() + ' ' + objectName + (records.size() == 1 ? '' : ' records')
            + ': ' + String.join(labels, '; ') + '.';
        List<SObject> exact = exactNameMatches(records, searchText);
        if (records.size() > 1 && exact.size() == 1) {
            msg += ' Exact name match: ' + VoiceAgentActionSupport.label(exact[0]) + '.';
        }
        return msg;
    }
}