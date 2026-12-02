/**
 * Agentforce action: update one Lead, Contact, Account or Opportunity
 * through VoiceCommandExecutor.
 *
 * The record is identified by Id, or by search text that must match exactly
 * one record. If the text matches none or several, nothing is changed and the
 * agent is asked to clarify with the user.
 *
 * Confirmation: turn on user confirmation for this action in Agentforce
 * Builder. That replaces the Telegram bot's "reply YES" step.
 */
public with sharing class VoiceAgentUpdateRecordAction {

    public class Request {
        @InvocableVariable(
            label='Object Name'
            description='Which object to update: Lead, Contact, Account or Opportunity.'
            required=true)
        public String objectName;

        @InvocableVariable(
            label='Record Id'
            description='Id of the record to update. Use this when you already have it from Find CRM Records.')
        public String recordId;

        @InvocableVariable(
            label='Search Text'
            description='Name or text identifying the record when there is no Id, for example "Acme". It must match exactly one record.')
        public String searchText;

        @InvocableVariable(
            label='Field Values JSON'
            description='JSON object of field API names to new values, for example {"Phone":"9876543210","Status":"Working - Contacted"}. Dates use YYYY-MM-DD.'
            required=true)
        public String fieldValuesJson;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the record was updated.')
        public Boolean success;

        @InvocableVariable(label='Record Id' description='Id of the updated record, or of the single match.')
        public String recordId;

        @InvocableVariable(label='Needs Clarification' description='True if the search text matched no record or several records; ask the user which one they mean.')
        public Boolean needsClarification;

        @InvocableVariable(label='Message' description='Plain-language result to tell the user.')
        public String message;
    }

    @InvocableMethod(
        label='Update CRM Record'
        description='Updates fields on one existing Lead, Contact, Account or Opportunity. Identify the record by Id or by search text that matches exactly one record. Use when the user asks to change, edit or update a record.'
        category='Voice CRM Agent')
    public static List<Response> updateRecords(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request req : requests) {
            responses.add(handle(req));
        }
        return responses;
    }

    private static Response handle(Request req) {
        Response res = new Response();
        res.success = false;
        res.needsClarification = false;
        try {
            String objectName = VoiceAgentActionSupport.normalizeObject(req.objectName);
            Map<String, Object> fields = VoiceAgentActionSupport.parseFields(req.fieldValuesJson, objectName);

            Id targetId;
            if (String.isNotBlank(req.recordId)) {
                targetId = VoiceAgentActionSupport.checkRecordId(req.recordId, objectName);
            } else if (String.isNotBlank(req.searchText)) {
                // Ask for one more than we need, so we can tell "one" from "several".
                List<SObject> matches = VoiceAgentFindRecordsAction.search(objectName, req.searchText.trim(), 6);
                // "Bunty" matches both "Bunty" and "Claude Bunty": prefer the one exact name.
                List<SObject> exact = VoiceAgentFindRecordsAction.exactNameMatches(matches, req.searchText.trim());
                if (matches.size() > 1 && exact.size() == 1) {
                    matches = exact;
                }
                if (matches.size() != 1) {
                    res.needsClarification = true;
                    res.message = clarification(objectName, req.searchText.trim(), matches);
                    return res;
                }
                targetId = matches[0].Id;
            } else {
                throw new VoiceAgentActionSupport.ActionException('Tell me which ' + objectName + ' to update, by name or Id.');
            }

            Map<String, Object> command = VoiceAgentActionSupport.newCommand('update', objectName);
            command.put('recordId', targetId);
            command.put('fields', fields);
            VoiceAgentExecutorAdapter.Result result = VoiceAgentExecutorAdapter.run(command);

            res.success = result.success;
            res.recordId = targetId;
            res.message = String.isNotBlank(result.message)
                ? result.message
                : (result.success ? objectName + ' ' + targetId + ' updated.' : 'The ' + objectName + ' was not updated.');
        } catch (VoiceAgentActionSupport.ActionException e) {
            res.message = e.getMessage();
        } catch (Exception e) {
            res.message = 'Could not update the record: ' + e.getMessage();
        }
        return res;
    }

    private static String clarification(String objectName, String searchText, List<SObject> matches) {
        if (matches.isEmpty()) {
            return 'No ' + objectName + ' matches "' + searchText + '". Nothing was changed.';
        }
        List<String> labels = new List<String>();
        for (SObject rec : matches) {
            labels.add(VoiceAgentActionSupport.label(rec));
        }
        String more = matches.size() > 5 ? ' (and more)' : '';
        return 'Several ' + objectName + ' records match "' + searchText + '"' + more + ': '
            + String.join(labels, '; ') + '. Which one should I update? Nothing was changed.';
    }
}