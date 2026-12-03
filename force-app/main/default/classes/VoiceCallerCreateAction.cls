/**
 * Agentforce action: create an Account (child of the caller's Account),
 * or a Contact / Opportunity under the caller's Account.
 */
public with sharing class VoiceCallerCreateAction {

    public class Request {
        @InvocableVariable(label='Session Token' description='Token from Identify Caller.' required=true)
        public String sessionToken;

        @InvocableVariable(label='Object Name' description='Account, Contact or Opportunity.' required=true)
        public String objectName;

        @InvocableVariable(label='Field Values JSON' description='JSON of field API names to values. Account: Name, Phone, Industry, Website, Description. Contact: FirstName, LastName, Email, Phone, Title, Description. Opportunity: Name, StageName, CloseDate (YYYY-MM-DD), Amount, Description.' required=true)
        public String fieldValuesJson;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the record was created.')
        public Boolean success;

        @InvocableVariable(label='Record Id' description='Id of the new record.')
        public String recordId;

        @InvocableVariable(label='Missing Fields' description='Comma-separated required fields still missing. Ask the caller for them and try again.')
        public String missingFields;

        @InvocableVariable(label='Message' description='Plain-language result to say to the caller.')
        public String message;
    }

    @InvocableMethod(
        label='Create Caller Record'
        description='Creates an Account (its Parent Account is the caller\'s Account), or a Contact or Opportunity under the caller\'s Account.'
        category='Voice CRM Agent')
    public static List<Response> create(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            res.success = false;
            try {
                VoiceCallerService.SaveResult r = VoiceCallerService.create(req.sessionToken, req.objectName, req.fieldValuesJson);
                res.success = r.success;
                res.recordId = r.recordId;
                res.missingFields = r.missingFields;
                res.message = r.message;
            } catch (VoiceCallerService.CallerException e) {
                res.message = e.getMessage();
            } catch (DmlException e) {
                res.message = 'The record was not created: ' + e.getDmlMessage(0);
            } catch (Exception e) {
                res.message = 'The record was not created: ' + e.getMessage();
            }
            out.add(res);
        }
        return out;
    }
}