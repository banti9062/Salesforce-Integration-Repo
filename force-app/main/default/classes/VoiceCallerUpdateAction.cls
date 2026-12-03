/**
 * Agentforce action: update one Contact or Opportunity of the caller's Account.
 */
public with sharing class VoiceCallerUpdateAction {

    public class Request {
        @InvocableVariable(label='Session Token' description='Token from Identify Caller.' required=true)
        public String sessionToken;

        @InvocableVariable(label='Object Name' description='Contact or Opportunity.' required=true)
        public String objectName;

        @InvocableVariable(label='Record Id' description='Id from Find Caller Records, if known.')
        public String recordId;

        @InvocableVariable(label='Search Text' description='Name of the record when there is no Id.')
        public String searchText;

        @InvocableVariable(label='Field Values JSON' description='JSON of field API names to new values, for example {"Phone":"9876543210"}.' required=true)
        public String fieldValuesJson;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the record was updated.')
        public Boolean success;

        @InvocableVariable(label='Record Id' description='Id of the updated record.')
        public String recordId;

        @InvocableVariable(label='Needs Clarification' description='True if no record or several records matched; ask the caller which one.')
        public Boolean needsClarification;

        @InvocableVariable(label='Message' description='Plain-language result to say to the caller.')
        public String message;
    }

    @InvocableMethod(
        label='Update Caller Record'
        description='Updates one Contact or Opportunity that belongs to the identified caller\'s Account.'
        category='Voice CRM Agent')
    public static List<Response> updateRecords(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            res.success = false;
            res.needsClarification = false;
            try {
                VoiceCallerService.SaveResult r = VoiceCallerService.updateRecord(
                    req.sessionToken, req.objectName, req.recordId, req.searchText, req.fieldValuesJson);
                res.success = r.success;
                res.recordId = r.recordId;
                res.needsClarification = r.needsClarification;
                res.message = r.message;
            } catch (VoiceCallerService.CallerException e) {
                res.message = e.getMessage();
            } catch (DmlException e) {
                res.message = 'The record was not updated: ' + e.getDmlMessage(0);
            } catch (Exception e) {
                res.message = 'The record was not updated: ' + e.getMessage();
            }
            out.add(res);
        }
        return out;
    }
}