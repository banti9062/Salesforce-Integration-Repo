/**
 * PRIVATE test endpoint for Postman. Needs a Salesforce login (OAuth access token).
 * Runs the same AI + executor logic as the Telegram bot, synchronously, and returns
 * the result as JSON. Nothing is sent to Telegram.
 *
 * Do NOT add this class to the Site guest profile: it must never be public.
 *
 * POST https://<my-domain>.my.salesforce.com/services/apexrest/voicebot/test
 * Body: {"text": "show latest leads"}            optional: "chatId" (default "postman")
 */
@RestResource(urlMapping='/voicebot/test')
global without sharing class VoiceBotTestResource {

    // Own chat id, so Postman tests and their YES/NO never mix with the Telegram chat
    public static final String DEFAULT_CHAT = 'postman';

    global class Response {
        public Boolean success;
        public String text;
        public String commandJson;
        public String status;
        public String message;
        public String recordId;
        public String logId;
        public String error;
    }

    @HttpPost
    global static void run() {
        RestResponse res = RestContext.response;
        res.addHeader('Content-Type', 'application/json');
        Response out = new Response();
        Voice_Command_Log__c log;

        try {
            Map<String, Object> body = parseBody(RestContext.request.requestBody);
            String text = body.get('text') == null ? '' : String.valueOf(body.get('text')).trim();
            String chatId = body.get('chatId') == null ? DEFAULT_CHAT : String.valueOf(body.get('chatId')).trim();
            out.text = text;

            if (String.isBlank(text)) {
                throw new VoiceBotConfig.VoiceBotException('Body must contain "text", e.g. {"text":"show latest leads"}.');
            }

            if (VoiceCommandJob.isConfirmation(text)) {
                // YES / NO: completes the newest pending request of this chatId
                out.status = 'Confirmation handled';
                out.message = VoiceCommandJob.confirm(chatId, text);
            } else {
                log = new Voice_Command_Log__c(Chat_Id__c = chatId, Transcript__c = text.left(5000));
                Id ownerId = VoiceBotConfig.defaultOwnerId();
                if (ownerId != null) {
                    log.OwnerId = ownerId;
                }

                // Callout first (Groq), then SOQL / DML
                out.commandJson = GroqClient.parseCommand(text);
                log.Command_JSON__c = out.commandJson == null ? null : out.commandJson.left(10000);

                VoiceCommandExecutor.Result r = VoiceCommandExecutor.run(out.commandJson);
                out.status = r.status;
                out.message = r.message;
                out.recordId = r.recordId;
                log.Status__c = r.status;
                log.Result__c = r.message.left(5000);
                log.Target_Record_Id__c = r.recordId;
            }
            out.success = true;
            res.statusCode = 200;
        } catch (Exception e) {
            out.success = false;
            out.error = e.getMessage();
            // 400 = problem with the request or command, 500 = unexpected error
            res.statusCode = e instanceof VoiceBotConfig.VoiceBotException ? 400 : 500;
            if (log != null) {
                log.Status__c = 'Failed';
                log.Result__c = (e.getMessage() + '\n' + e.getStackTraceString()).left(5000);
            }
        }

        if (log != null) {
            try {
                insert log;
                out.logId = log.Id;
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Could not save Voice_Command_Log__c: ' + e.getMessage());
            }
        }
        res.responseBody = Blob.valueOf(JSON.serializePretty(out, true));
    }

    private static Map<String, Object> parseBody(Blob raw) {
        try {
            Object parsed = JSON.deserializeUntyped(raw == null ? '{}' : raw.toString());
            return parsed instanceof Map<String, Object> ? (Map<String, Object>) parsed : new Map<String, Object>();
        } catch (Exception e) {
            throw new VoiceBotConfig.VoiceBotException('Body is not valid JSON.');
        }
    }
}
