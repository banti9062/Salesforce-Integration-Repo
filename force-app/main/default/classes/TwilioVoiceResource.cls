/**
 * Twilio voice webhooks for the phone agent, served by the VoiceBot Site:
 *   https://<site>/voicebot/services/apexrest/twilio/voice/incoming  (number's "A call comes in")
 *   https://<site>/voicebot/services/apexrest/twilio/voice/speech    (Gather action, set by us: says "one moment" at once)
 *   https://<site>/voicebot/services/apexrest/twilio/voice/process   (Redirect after "one moment": asks the agent, speaks the reply)
 *   https://<site>/voicebot/services/apexrest/twilio/voice/status    (number's "Call status changes")
 *
 * Call loop: Twilio transcribes the caller's speech -> we send the text to the
 * Agentforce agent through the Agent API -> we answer with TwiML that speaks
 * the agent's reply and listens again.
 *
 * Every request must carry a valid X-Twilio-Signature and come from a number
 * in Voice_Phone_Settings__c.Allowed_Callers__c. Settings: VoicePhoneSettings.
 * Independent of the Telegram bot.
 */
@RestResource(urlMapping='/twilio/voice/*')
global without sharing class TwilioVoiceResource {

    @TestVisible private static final String GREETING =
        'Welcome to the Voice CRM agent! Please tell me your name or phone number.';
    @TestVisible private static final String NOT_AVAILABLE = 'Sorry, the voice agent is not available right now. Goodbye.';
    @TestVisible private static final String GOODBYE = 'Okay, goodbye!';
    private static final String NO_INPUT = 'Sorry, I did not catch that. Please say it again.';
    private static final String ERROR_REPLY = 'Sorry, something went wrong on my side. Please try again.';
    private static final String SPEECH_HINTS =
        'my name is, my phone number is, create, find, update, delete, how many, search, contact, contacts, account, accounts, opportunity, opportunities, '
        + 'phone number, email, company, industry, status, stage, amount, close date, yes, no, Agentforce';
    /** Said straight after the caller speaks, while the agent works; rotates each turn. */
    @TestVisible private static final List<String> FILLERS = new List<String>{
        // About 3 seconds each, so the phrase covers most of the agent's thinking time.
        'Okay, please hold on, I am checking that in Salesforce.',
        'Sure, one moment please, I am working on it in Salesforce.',
        'Alright, give me a few seconds while I look that up.',
        'Got it, please stay on the line while I check that for you.'
    };
    private static final Set<String> BYE_PHRASES = new Set<String>{
        'bye', 'goodbye', 'good bye', 'bye bye', 'thats all', 'that is all', 'hang up', 'end the call', 'end call'
    };

    @HttpPost
    global static void handle() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        String action = req.requestURI.substringAfterLast('/').toLowerCase();
        Map<String, String> params = req.params == null ? new Map<String, String>() : req.params;

        if (VoicePhoneSettings.validateSignature() && !isAuthorized(req, action, params)) {
            res.statusCode = 403;
            return;
        }

        String twiml;
        try {
            if (action == 'incoming') {
                twiml = onIncoming(params);
            } else if (action == 'speech') {
                twiml = onSpeech(params);
            } else if (action == 'process') {
                twiml = onProcess(params);
            } else if (action == 'status') {
                onStatus(params);
                twiml = new Twiml().toXml();
            } else {
                res.statusCode = 404;
                return;
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'TwilioVoiceResource: ' + e.getMessage() + '\n' + e.getStackTraceString());
            twiml = new Twiml().say(NOT_AVAILABLE).hangup().toXml();
        }
        res.statusCode = 200;
        res.addHeader('Content-Type', 'text/xml');
        res.responseBody = Blob.valueOf(twiml);
    }

    // ------------------------------------------------------------------ handlers

    private static String onIncoming(Map<String, String> p) {
        if (!VoicePhoneSettings.isEnabled()) {
            return new Twiml().say(NOT_AVAILABLE).hangup().toXml();
        }
        if (!VoicePhoneSettings.isAllowedCaller(p.get('From'))) {
            return new Twiml().reject().toXml();
        }
        Voice_Call__c call = new Voice_Call__c(
            Call_Sid__c = p.get('CallSid'),
            From_Number__c = p.get('From'),
            Status__c = 'In Progress',
            Sequence__c = 0,
            Transcript__c = 'Agent: ' + GREETING
        );
        upsert call Call_Sid__c;
        return new Twiml().gatherSpeech(GREETING).toXml();
    }

    private static String onSpeech(Map<String, String> p) {
        if (!VoicePhoneSettings.isEnabled() || !VoicePhoneSettings.isAllowedCaller(p.get('From'))) {
            return new Twiml().say(NOT_AVAILABLE).hangup().toXml();
        }
        Voice_Call__c call = findCall(p.get('CallSid'), p.get('From'));
        String speech = p.get('SpeechResult') == null ? '' : p.get('SpeechResult').trim();

        if (String.isBlank(speech)) {
            // Log what Twilio sent, so a call where the caller "was not heard" can be checked later.
            appendTranscript(call, '(no speech recognised; Confidence=' + p.get('Confidence')
                + ', CallStatus=' + p.get('CallStatus') + ')');
            if (call.Status__c == 'No Input') {
                call.Status__c = 'Completed';
                appendTranscript(call, 'Agent: I still cannot hear you. Goodbye.');
                upsert call Call_Sid__c;
                return new Twiml().say('I still cannot hear you. Goodbye.').hangup().toXml();
            }
            call.Status__c = 'No Input';
            upsert call Call_Sid__c;
            return new Twiml().gatherSpeech(NO_INPUT).toXml();
        }

        // Phones that record calls play "this call will be recorded"; Twilio
        // transcribes it as if the caller said it. Ignore it and keep listening.
        if (isRecordingNotice(speech)) {
            appendTranscript(call, '(ignored recording notice: ' + speech + ')');
            upsert call Call_Sid__c;
            return new Twiml().gatherSpeech(null).toXml();
        }

        appendTranscript(call, 'Caller: ' + speech);

        if (isGoodbye(speech)) {
            if (String.isNotBlank(call.Agent_Session_Id__c)) {
                try {
                    AgentforceAgentClient.endSession(call.Agent_Session_Id__c);
                } catch (Exception e) {
                    call.Last_Error__c = e.getMessage();
                }
            }
            call.Status__c = 'Completed';
            appendTranscript(call, 'Agent: ' + GOODBYE);
            upsert call Call_Sid__c;
            return new Twiml().say(GOODBYE).hangup().toXml();
        }

        // Answer at once with a short phrase so the caller knows we are working,
        // then Twilio calls /process, which asks the agent (a few seconds).
        Integer turn = (call.Sequence__c == null ? 0 : call.Sequence__c.intValue());
        call.Pending_Speech__c = speech;
        upsert call Call_Sid__c;
        return new Twiml().say(FILLERS.get(Math.mod(turn, FILLERS.size()))).redirect('process').toXml();
    }

    private static String onProcess(Map<String, String> p) {
        if (!VoicePhoneSettings.isEnabled() || !VoicePhoneSettings.isAllowedCaller(p.get('From'))) {
            return new Twiml().say(NOT_AVAILABLE).hangup().toXml();
        }
        Voice_Call__c call = findCall(p.get('CallSid'), p.get('From'));
        String speech = call.Pending_Speech__c;
        if (String.isBlank(speech)) {
            // Nothing waiting (for example Twilio retried the redirect): just listen again.
            return new Twiml().gatherSpeech(null).toXml();
        }

        // Callouts first (no DML may happen before them in this request).
        String reply;
        try {
            if (String.isBlank(call.Agent_Session_Id__c)) {
                Id agentId = AgentforceAgentClient.resolveAgentId(VoicePhoneSettings.agentApiName());
                AgentforceAgentClient.Session s = AgentforceAgentClient.startSession(
                    agentId, call.Call_Sid__c, VoicePhoneSettings.bypassAgentUser());
                call.Agent_Session_Id__c = s.sessionId;
            }
            Integer seq = (call.Sequence__c == null ? 0 : call.Sequence__c.intValue()) + 1;
            reply = AgentforceAgentClient.sendMessage(call.Agent_Session_Id__c, seq, speech);
            call.Sequence__c = seq;
            call.Status__c = 'In Progress';
            if (String.isBlank(reply)) {
                reply = 'Done. Anything else?';
            }
        } catch (Exception e) {
            call.Last_Error__c = (e.getMessage() + '\n' + e.getStackTraceString()).left(32000);
            reply = ERROR_REPLY;
        }

        String spoken = forSpeech(reply);
        appendTranscript(call, 'Agent: ' + spoken);
        call.Pending_Speech__c = null;
        upsert call Call_Sid__c;
        return new Twiml().gatherSpeech(spoken).toXml();
    }

    private static void onStatus(Map<String, String> p) {
        List<Voice_Call__c> calls = [
            SELECT Id, Call_Sid__c, Agent_Session_Id__c, Status__c
            FROM Voice_Call__c WHERE Call_Sid__c = :p.get('CallSid') LIMIT 1
        ];
        if (calls.isEmpty()) {
            return;
        }
        Voice_Call__c call = calls[0];
        String twilioStatus = p.get('CallStatus');
        Set<String> finished = new Set<String>{ 'completed', 'busy', 'failed', 'no-answer', 'canceled' };
        if (twilioStatus != null && finished.contains(twilioStatus.toLowerCase())) {
            if (String.isNotBlank(call.Agent_Session_Id__c) && call.Status__c != 'Completed') {
                try {
                    AgentforceAgentClient.endSession(call.Agent_Session_Id__c);
                } catch (Exception e) {
                    call.Last_Error__c = e.getMessage();
                }
            }
            call.Status__c = 'Completed';
            update call;
        }
    }

    // ------------------------------------------------------------------ helpers

    /**
     * A request is accepted when either:
     *  - it carries X-Twilio-Signature and the signature is valid, or
     *  - it has no signature but its ?key= matches Webhook_Key__c.
     * The second path exists because the trial "Try out Voice" custom webhook
     * reaches us through TwilioProxy without a signature.
     */
    @TestVisible
    private static Boolean isAuthorized(RestRequest req, String action, Map<String, String> params) {
        String key = params.get('key');
        String signature = header(req, 'X-Twilio-Signature');

        if (String.isNotBlank(signature)) {
            String base = VoicePhoneSettings.webhookBaseUrl();
            if (base == null) {
                return false;
            }
            // Twilio signs the full URL (query string included) plus the POST
            // parameters; Apex merges query parameters into params, so take
            // "key" back out of the signed parameter set.
            Map<String, String> postParams = params.clone();
            postParams.remove('key');
            String url = base + '/' + action + (key == null ? '' : '?key=' + EncodingUtil.urlEncode(key, 'UTF-8'));
            return TwilioRequestValidator.isValid(url, postParams, signature, VoicePhoneSettings.twilioAuthToken());
        }

        String expected = VoicePhoneSettings.webhookKey();
        return expected != null && key != null && sameSecret(expected, key);
    }

    private static Boolean sameSecret(String a, String b) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(a)))
            == EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(b)));
    }

    private static String header(RestRequest req, String name) {
        for (String k : req.headers.keySet()) {
            if (k.equalsIgnoreCase(name)) {
                return req.headers.get(k);
            }
        }
        return null;
    }

    private static Voice_Call__c findCall(String callSid, String fromNumber) {
        List<Voice_Call__c> calls = [
            SELECT Id, Call_Sid__c, From_Number__c, Agent_Session_Id__c, Sequence__c, Status__c, Transcript__c, Last_Error__c, Pending_Speech__c
            FROM Voice_Call__c WHERE Call_Sid__c = :callSid LIMIT 1
        ];
        if (!calls.isEmpty()) {
            return calls[0];
        }
        return new Voice_Call__c(Call_Sid__c = callSid, From_Number__c = fromNumber, Sequence__c = 0, Status__c = 'In Progress');
    }

    private static void appendTranscript(Voice_Call__c call, String line) {
        String t = (call.Transcript__c == null ? '' : call.Transcript__c + '\n') + line;
        call.Transcript__c = t.right(131000);
    }

    @TestVisible
    private static Boolean isGoodbye(String speech) {
        String s = speech.toLowerCase().replaceAll('[^a-z ]', '').normalizeSpace();
        if (BYE_PHRASES.contains(s)) {
            return true;
        }
        for (String phrase : BYE_PHRASES) {
            if (s.endsWith(' ' + phrase)) {
                return true; // "ok thanks bye"
            }
        }
        return false;
    }

    @TestVisible
    private static Boolean isRecordingNotice(String speech) {
        String s = speech.toLowerCase().replaceAll('[^a-z ]', '').normalizeSpace();
        return s.contains('call will be recorded') || s.contains('call is being recorded')
            || s.contains('call may be recorded') || s.contains('call is recorded')
            || s == 'please call will be recorded' || s.startsWith('this call recording');
    }

    /** Removes things that sound bad on a phone: links, record Ids, markdown, emoji. */
    @TestVisible
    private static String forSpeech(String text) {
        String s = text == null ? '' : text;
        s = s.replaceAll('https?://\\S+', '');
        s = s.replaceAll('(?i)\\bURL\\s?Redacted\\b', ''); // Agent API masks links as "URLRedacted"
        // Keep Latin and Devanagari letters, digits and punctuation; drop emoji and symbols.
        s = s.replaceAll('[^\\x20-\\x7E\\u00C0-\\u024F\\u0900-\\u097F\\n]', '');
        s = s.replaceAll('\\(\\s*[a-zA-Z0-9]{15}(?:[a-zA-Z0-9]{3})?\\s*\\)', '');
        s = s.replaceAll('[*_#`>]', '');
        s = s.normalizeSpace().replaceAll('\\s+([.,!?;:])', '$1');
        return s.length() > 1200 ? s.left(1200) + '...' : s;
    }

    // ------------------------------------------------------------------ TwiML

    @TestVisible
    public class Twiml {
        private List<String> verbs = new List<String>();

        public Twiml say(String text) {
            verbs.add(sayTag(text));
            return this;
        }

        /** Tells Twilio to POST the call to another of our endpoints next (same key as the Gather). */
        public Twiml redirect(String endpoint) {
            verbs.add('<Redirect method="POST">' + esc(endpointUrl(endpoint)) + '</Redirect>');
            return this;
        }

        private String endpointUrl(String endpoint) {
            String url = VoicePhoneSettings.webhookBaseUrl() == null ? endpoint : VoicePhoneSettings.webhookBaseUrl() + '/' + endpoint;
            if (VoicePhoneSettings.webhookKey() != null) {
                url += '?key=' + EncodingUtil.urlEncode(VoicePhoneSettings.webhookKey(), 'UTF-8');
            }
            return url;
        }

        /** Speaks text, then listens; Twilio posts the result to /speech. */
        public Twiml gatherSpeech(String text) {
            String action = endpointUrl('speech');
            // speechTimeout=2: wait 2 s of silence before sending, so a phone
            // number spoken in chunks ("98765 ... 43210") stays one sentence.
            // timeout=8: the caller gets 8 s (Twilio default 5) to start talking after the prompt.
            // hints: words the recogniser should prefer ("create", not "skating").
            verbs.add('<Gather input="speech" method="POST" action="' + esc(action) + '"'
                + ' language="' + esc(VoicePhoneSettings.language()) + '"'
                + ' timeout="8" speechTimeout="2" speechModel="phone_call" enhanced="true" actionOnEmptyResult="true"'
                + ' hints="' + esc(SPEECH_HINTS) + '">'
                + (String.isBlank(text) ? '' : sayTag(text)) + '</Gather>');
            return this;
        }

        public Twiml hangup() {
            verbs.add('<Hangup/>');
            return this;
        }

        public Twiml reject() {
            verbs.add('<Reject reason="rejected"/>');
            return this;
        }

        public String toXml() {
            return '<?xml version="1.0" encoding="UTF-8"?><Response>' + String.join(verbs, '') + '</Response>';
        }

        private String sayTag(String text) {
            String voice = VoicePhoneSettings.language().startsWithIgnoreCase('en-IN') ? 'Polly.Aditi' : 'Polly.Joanna';
            return '<Say voice="' + voice + '" language="' + esc(VoicePhoneSettings.language()) + '">' + esc(text) + '</Say>';
        }

        private String esc(String s) {
            return s == null ? '' : s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')
                .replace('"', '&quot;').replace('\'', '&apos;');
        }
    }
}
