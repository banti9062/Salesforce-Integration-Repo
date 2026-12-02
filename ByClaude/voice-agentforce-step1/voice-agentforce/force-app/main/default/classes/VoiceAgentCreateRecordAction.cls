/**
 * Agentforce action: create one Lead, Contact, Account or Opportunity
 * through VoiceCommandExecutor.
 */
public with sharing class VoiceAgentCreateRecordAction {

    public class Request {
        @InvocableVariable(
            label='Object Name'
            description='Which object to create: Lead, Contact, Account or Opportunity.'
            required=true)
        public String objectName;

        @InvocableVariable(
            label='Field Values JSON'
            description='JSON object of field API names to values, for example {"FirstName":"Ravi","LastName":"Shah","Company":"Acme"}. Required fields: Lead needs LastName and Company; Contact needs LastName; Account needs Name; Opportunity needs Name, StageName and CloseDate in YYYY-MM-DD format.'
            required=true)
        public String fieldValuesJson;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the record was created.')
        public Boolean success;

        @InvocableVariable(label='Record Id' description='Id of the new record.')
        public String recordId;

        @InvocableVariable(label='Message' description='Plain-language result to tell the user.')
        public String message;
    }

    @InvocableMethod(
        label='Create CRM Record'
        description='Creates one Lead, Contact, Account or Opportunity with the field values the user gave. Use when the user asks to add, create or log a new record.'
        category='Voice CRM Agent')
    public static List<Response> createRecords(List<Request> requests) {
        // Agents send one request per call; the loop keeps the method valid
        // if it is ever called from a Flow with several requests.
        List<Response> responses = new List<Response>();
        for (Request req : requests) {
            responses.add(handle(req));
        }
        return responses;
    }

    private static Response handle(Request req) {
        Response res = new Response();
        res.success = false;
        try {
            String objectName = VoiceAgentActionSupport.normalizeObject(req.objectName);
            Map<String, Object> fields = VoiceAgentActionSupport.parseFields(req.fieldValuesJson, objectName);

            Map<String, Object> command = VoiceAgentActionSupport.newCommand('create', objectName);
            command.put('fields', fields);
            VoiceAgentExecutorAdapter.Result result = VoiceAgentExecutorAdapter.run(command);

            res.success = result.success;
            res.recordId = result.recordId;
            res.message = String.isNotBlank(result.message)
                ? result.message
                : (result.success ? objectName + ' created: ' + result.recordId : 'The ' + objectName + ' was not created.');
        } catch (VoiceAgentActionSupport.ActionException e) {
            res.message = e.getMessage();
        } catch (Exception e) {
            res.message = 'Could not create the record: ' + e.getMessage();
        }
        return res;
    }
}
