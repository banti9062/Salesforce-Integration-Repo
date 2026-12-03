/**
 * Agentforce action: list and count the caller's Contacts or Opportunities.
 */
public with sharing class VoiceCallerFindAction {

    public class Request {
        @InvocableVariable(label='Session Token' description='Token from Identify Caller.' required=true)
        public String sessionToken;

        @InvocableVariable(label='Object Name' description='Contact or Opportunity.' required=true)
        public String objectName;

        @InvocableVariable(label='Search Text' description='Optional part of a name to filter by. Leave empty to list or count all.')
        public String searchText;
    }

    public class Response {
        @InvocableVariable(label='Success' description='True if the search ran.')
        public Boolean success;

        @InvocableVariable(label='Total Count' description='How many records match.')
        public Integer totalCount;

        @InvocableVariable(label='Records JSON' description='Up to 20 matching records with Id, Name and key fields.')
        public String recordsJson;

        @InvocableVariable(label='Message' description='Plain-language result to say to the caller.')
        public String message;
    }

    @InvocableMethod(
        label='Find Caller Records'
        description='Lists and counts the Contacts or Opportunities that belong to the identified caller\'s Account. Use for "how many contacts do I have" or "show my opportunities".'
        category='Voice CRM Agent')
    public static List<Response> find(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            res.success = false;
            res.totalCount = 0;
            try {
                VoiceCallerService.FindResult r = VoiceCallerService.find(req.sessionToken, req.objectName, req.searchText);
                res.success = r.success;
                res.totalCount = r.totalCount;
                res.recordsJson = JSON.serialize(r.records);
                res.message = r.message;
            } catch (VoiceCallerService.CallerException e) {
                res.message = e.getMessage();
            } catch (Exception e) {
                res.message = 'Sorry, I could not look that up: ' + e.getMessage();
            }
            out.add(res);
        }
        return out;
    }
}