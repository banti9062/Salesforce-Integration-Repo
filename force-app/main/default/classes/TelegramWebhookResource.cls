/**
 * Public endpoint Telegram calls for every new message.
 * URL: https://<your-site-domain>/<site-path>/services/apexrest/telegram/webhook
 *
 * Runs as the Site Guest User, so it does NO DML and NO heavy work.
 * It only validates the request and publishes a Platform Event, then returns 200 fast.
 */
@RestResource(urlMapping='/telegram/webhook')
global without sharing class TelegramWebhookResource {

    @HttpPost
    global static void handleUpdate() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        res.statusCode = 200;

        try {
            // 1. Check the secret token Telegram sends (set via setWebhook secret_token)
            String expected = VoiceBotConfig.get().Webhook_Secret__c;
            String received = header(req, 'X-Telegram-Bot-Api-Secret-Token');
            if (String.isBlank(expected) || received == null || !received.equals(expected)) {
                res.statusCode = 401;
                return;
            }

            // 2. Read the message
            Map<String, Object> upd = (Map<String, Object>) JSON.deserializeUntyped(req.requestBody.toString());
            Map<String, Object> msg = (Map<String, Object>) upd.get('message');
            if (msg == null) {
                return;
            }
            Map<String, Object> chat = (Map<String, Object>) msg.get('chat');
            String chatId = chat == null ? null : String.valueOf(chat.get('id'));

            // 3. Only allowed chats (your own chat id)
            if (!VoiceBotConfig.isAllowedChat(chatId)) {
                return;
            }

            String fileId;
            Map<String, Object> voice = (Map<String, Object>) msg.get('voice');
            if (voice == null) {
                voice = (Map<String, Object>) msg.get('audio');
            }
            if (voice != null) {
                fileId = (String) voice.get('file_id');
            }
            String text = (String) msg.get('text');
            if (String.isBlank(fileId) && String.isBlank(text)) {
                return;
            }

            // 4. Hand off to the Platform Event trigger (runs as Automated Process user)
            Database.SaveResult sr = EventBus.publish(new Voice_Command__e(
                Chat_Id__c = chatId,
                File_Id__c = fileId,
                Message_Text__c = text == null ? null : text.left(5000)
            ));
            if (!sr.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'Voice_Command__e publish failed: ' + sr.getErrors());
            }
        } catch (Exception e) {
            // Always answer 200 so Telegram does not keep retrying the same update
            System.debug(LoggingLevel.ERROR, 'Telegram webhook error: ' + e.getMessage() + '\n' + e.getStackTraceString());
        }
    }

    private static String header(RestRequest req, String name) {
        for (String key : req.headers.keySet()) {
            if (key.equalsIgnoreCase(name)) {
                return req.headers.get(key);
            }
        }
        return null;
    }
}
