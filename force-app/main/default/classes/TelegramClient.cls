/**
 * Telegram Bot API calls: download a voice file, send a text reply.
 */
public without sharing class TelegramClient {

    private static final String API = 'https://api.telegram.org';

    private static String token() {
        return VoiceBotConfig.get().Telegram_Bot_Token__c;
    }

    /** Resolves file_id -> file_path, then downloads the audio bytes (.oga / .ogg opus). */
    public static Blob downloadFile(String fileId) {
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(API + '/bot' + token() + '/getFile?file_id=' + EncodingUtil.urlEncode(fileId, 'UTF-8'));
        req.setTimeout(20000);
        HttpResponse res = new Http().send(req);
        ensureOk(res, 'Telegram getFile');

        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Map<String, Object> result = (Map<String, Object>) body.get('result');
        String filePath = result == null ? null : (String) result.get('file_path');
        if (String.isBlank(filePath)) {
            throw new VoiceBotConfig.VoiceBotException('Telegram did not return a file path for the voice note.');
        }

        HttpRequest dl = new HttpRequest();
        dl.setMethod('GET');
        dl.setEndpoint(API + '/file/bot' + token() + '/' + filePath);
        dl.setTimeout(60000);
        HttpResponse fileRes = new Http().send(dl);
        ensureOk(fileRes, 'Telegram file download');
        return fileRes.getBodyAsBlob();
    }

    public static void sendMessage(String chatId, String text) {
        HttpRequest req = new HttpRequest();
        req.setMethod('POST');
        req.setEndpoint(API + '/bot' + token() + '/sendMessage');
        req.setHeader('Content-Type', 'application/json');
        req.setTimeout(20000);
        req.setBody(JSON.serialize(new Map<String, Object>{
            'chat_id' => chatId,
            'text' => String.isBlank(text) ? '(empty reply)' : text.left(4000)
        }));
        HttpResponse res = new Http().send(req);
        ensureOk(res, 'Telegram sendMessage');
    }

    private static void ensureOk(HttpResponse res, String step) {
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            String body = res.getBody() == null ? '' : res.getBody().left(300);
            throw new VoiceBotConfig.VoiceBotException(step + ' failed: HTTP ' + res.getStatusCode() + ' ' + body);
        }
    }
}
