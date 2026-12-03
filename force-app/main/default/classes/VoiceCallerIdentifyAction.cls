/**
 * Agentforce action: identify the phone caller as one Account by name or phone number.
 * On success it returns a session token that every other Voice Caller action needs.
 */
public with sharing class VoiceCallerIdentifyAction {

    public class Request {
        @InvocableVariable(label='Name or Phone' description='What the caller said to identify themselves: their name, company name or phone number.' required=true)
        public String nameOrPhone;

        @InvocableVariable(label='Phone' description='Caller phone number, when they gave it in addition to the name (used when several accounts share a name).')
        public String phone;
    }

    public class Response {
        @InvocableVariable(label='Status' description='identified, need_phone or not_found.')
        public String status;

        @InvocableVariable(label='Session Token' description='Pass this to every other Voice Caller action. Empty unless status is identified.')
        public String sessionToken;

        @InvocableVariable(label='Account Name' description='Name of the identified Account.')
        public String accountName;

        @InvocableVariable(label='Message' description='Plain-language result to say to the caller.')
        public String message;
    }

    @InvocableMethod(
        label='Identify Caller'
        description='Finds the caller\'s Account from the name or phone number they said. Use at the start of a call before any record work.'
        category='Voice CRM Agent')
    public static List<Response> identify(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            try {
                VoiceCallerService.IdentifyResult r = VoiceCallerService.identify(req.nameOrPhone, req.phone);
                res.status = r.status;
                res.sessionToken = r.sessionToken == null ? '' : r.sessionToken;
                res.accountName = r.accountName;
                res.message = r.message;
            } catch (Exception e) {
                res.status = 'not_found';
                res.sessionToken = '';
                res.message = 'Sorry, I could not look up your account: ' + e.getMessage();
            }
            out.add(res);
        }
        return out;
    }
}