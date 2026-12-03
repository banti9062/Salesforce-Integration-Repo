/**
 * Agentforce action: delete one Contact or Opportunity of the caller's Account.
 * The agent must read the options and get a clear "yes" before calling it.
 */
public with sharing class VoiceCallerDeleteAction {

    public class Request {
        @InvocableVariable(label='Session Token' description='Token from Identify Caller.' required=true)
        public String sessionToken;

        @InvocableVariable(label='Object Name' description='Contact or Opportunity.' required=true)
        public String objectName;

        @InvocableVariable(label='Record Id' description='Id from Find Caller Records, if known.')
        public String recordId;

        @InvocableVariable(label='Search Text' description='Name of the record when there is no Id.')
        public String searchText;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the record was deleted.')
        public Boolean success;

        @InvocableVariable(label='Needs Clarification' description='True if no record or several records matched; read the options and ask which one.')
        public Boolean needsClarification;

        @InvocableVariable(label='Message' description='Plain-language result to say to the caller.')
        public String message;
    }

    @InvocableMethod(
        label='Delete Caller Record'
        description='Deletes one Contact or Opportunity that belongs to the identified caller\'s Account, after the caller confirmed.'
        category='Voice CRM Agent')
    public static List<Response> deleteRecords(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            res.success = false;
            res.needsClarification = false;
            try {
                VoiceCallerService.SaveResult r = VoiceCallerService.deleteRecord(
                    req.sessionToken, req.objectName, req.recordId, req.searchText);
                res.success = r.success;
                res.needsClarification = r.needsClarification;
                res.message = r.message;
            } catch (VoiceCallerService.CallerException e) {
                res.message = e.getMessage();
            } catch (DmlException e) {
                res.message = 'The record was not deleted: ' + e.getDmlMessage(0);
            } catch (Exception e) {
                res.message = 'The record was not deleted: ' + e.getMessage();
            }
            out.add(res);
        }
        return out;
    }
}