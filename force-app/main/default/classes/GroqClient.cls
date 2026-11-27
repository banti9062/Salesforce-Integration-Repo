/**
 * Groq (OpenAI-compatible) API calls:
 *  - transcribe(): Whisper speech-to-text
 *  - parseCommand(): LLM turns the sentence into one JSON command
 */
public without sharing class GroqClient {

    private static final String API = 'https://api.groq.com/openai/v1';
    private static final String STT_MODEL = 'whisper-large-v3-turbo';
    // Vocabulary hint so Whisper spells Salesforce words correctly
    private static final String STT_HINT = 'Salesforce, Lead, Contact, Account, Opportunity, Closed Won, Closed Lost, Prospecting.';

    public static String transcribe(Blob audio, String fileName) {
        // Apex has no multipart helper, so build the body as hex and convert back to a Blob
        String boundary = 'SFVoiceBot' + EncodingUtil.convertToHex(Crypto.generateAesKey(128));
        String crlf = '\r\n';
        String head =
              textPart(boundary, 'model', STT_MODEL)
            + textPart(boundary, 'response_format', 'json')
            + textPart(boundary, 'prompt', STT_HINT)
            + '--' + boundary + crlf
            + 'Content-Disposition: form-data; name="file"; filename="' + fileName + '"' + crlf
            + 'Content-Type: audio/ogg' + crlf + crlf;
        String tail = crlf + '--' + boundary + '--' + crlf;

        Blob body = EncodingUtil.convertFromHex(
              EncodingUtil.convertToHex(Blob.valueOf(head))
            + EncodingUtil.convertToHex(audio)
            + EncodingUtil.convertToHex(Blob.valueOf(tail))
        );

        HttpRequest req = new HttpRequest();
        req.setMethod('POST');
        req.setEndpoint(API + '/audio/transcriptions');
        req.setHeader('Authorization', 'Bearer ' + VoiceBotConfig.get().Groq_API_Key__c);
        req.setHeader('Content-Type', 'multipart/form-data; boundary=' + boundary);
        req.setBodyAsBlob(body);
        req.setTimeout(60000);
        HttpResponse res = new Http().send(req);
        ensureOk(res, 'Groq transcription');

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        return (String) parsed.get('text');
    }

    public static String parseCommand(String transcript) {
        Map<String, Object> payload = new Map<String, Object>{
            'model' => VoiceBotConfig.chatModel(),
            'temperature' => 0,
            'response_format' => new Map<String, Object>{ 'type' => 'json_object' },
            'messages' => new List<Object>{
                new Map<String, Object>{ 'role' => 'system', 'content' => systemPrompt() },
                new Map<String, Object>{ 'role' => 'user', 'content' => transcript }
            }
        };

        HttpRequest req = new HttpRequest();
        req.setMethod('POST');
        req.setEndpoint(API + '/chat/completions');
        req.setHeader('Authorization', 'Bearer ' + VoiceBotConfig.get().Groq_API_Key__c);
        req.setHeader('Content-Type', 'application/json');
        req.setBody(JSON.serialize(payload));
        req.setTimeout(60000);
        HttpResponse res = new Http().send(req);
        ensureOk(res, 'Groq chat');

        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        List<Object> choices = (List<Object>) parsed.get('choices');
        if (choices == null || choices.isEmpty()) {
            throw new VoiceBotConfig.VoiceBotException('Groq returned no answer.');
        }
        Map<String, Object> message = (Map<String, Object>) ((Map<String, Object>) choices[0]).get('message');
        return (String) message.get('content');
    }

    private static String systemPrompt() {
        return String.join(new List<String>{
            'You turn ONE spoken request into ONE Salesforce command as a JSON object. Reply with JSON only.',
            'The user may speak English, Hindi, Gujarati or a mix (Hinglish). Write field values in English (Latin script). Keep people and company names as spoken.',
            'Today is ' + Datetime.now().format('EEEE') + ', ' + String.valueOf(Date.today()) + '. Convert relative dates (tomorrow, next Friday) to YYYY-MM-DD.',
            'Numbers must be plain numbers (50k = 50000, 2 lakh = 200000).',
            'Allowed objects and fields (use these exact API names and nothing else):',
            VoiceCommandExecutor.schemaForPrompt(),
            'JSON shape:',
            '{"action":"create|read|update|delete|unknown","object":"API name","match":{"Field":"value"},"fields":{"Field":"value"},"returnFields":["Field"],"reply":"text"}',
            'Rules:',
            '- create: put the values in "fields".',
            '- read: put search values in "match" (can be empty for recent records) and the fields the user wants to see in "returnFields".',
            '- update: "match" identifies the record, "fields" contains ONLY the new values.',
            '- delete: "match" identifies the record.',
            '- For people (Lead, Contact) you may use Name in "match" for the full name; in "fields" use FirstName and LastName.',
            '- For picklist fields use one of the listed values exactly.',
            '- If the request is unclear, misses required information, or is not about these objects, use action "unknown" and ask one short question in "reply".'
        }, '\n');
    }

    private static String textPart(String boundary, String name, String value) {
        return '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="' + name + '"\r\n\r\n'
            + value + '\r\n';
    }

    private static void ensureOk(HttpResponse res, String step) {
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            String body = res.getBody() == null ? '' : res.getBody().left(300);
            throw new VoiceBotConfig.VoiceBotException(step + ' failed: HTTP ' + res.getStatusCode() + ' ' + body);
        }
    }
}
