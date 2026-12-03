@IsTest
private class TwilioVoiceResourceTest {

    private static final String BASE = 'https://example.my.salesforce-sites.com/voicebot/services/apexrest/twilio/voice';
    private static final String TOKEN = 'test_auth_token_123';
    private static final String CALLER = '+919876543210';
    private static final String CALL_SID = 'CA00000000000000000000000000000001';
    private static final String WEBHOOK_KEY = 'k3y-Test_123';

    // ---------------------------------------------------------------- setup

    @TestSetup
    static void settings() {
        insert new Voice_Phone_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Phone_Agent_Enabled__c = true,
            Allowed_Callers__c = '+91 98765-43210, +14155550100',
            Twilio_Auth_Token__c = TOKEN,
            Webhook_Base_Url__c = BASE + '/',
            Agent_Api_Name__c = '0XxjV000000p2vpSAA',
            Speech_Language__c = 'en-IN',
            Validate_Signature__c = true,
            Webhook_Key__c = WEBHOOK_KEY
        );
    }

    /** Fake Agent API. */
    private class AgentApiMock implements HttpCalloutMock {
        Integer messageStatus = 200;
        List<String> calls = new List<String>();

        public HttpResponse respond(HttpRequest req) {
            calls.add(req.getMethod() + ' ' + req.getEndpoint());
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            if (req.getMethod() == 'DELETE') {
                res.setStatusCode(204);
                res.setBody('');
            } else if (req.getEndpoint().endsWith('/messages')) {
                res.setStatusCode(messageStatus);
                res.setBody(messageStatus == 200
                    ? '{"messages":[{"type":"Inform","message":"Here is the Account I found.","result":[{"type":"copilotActionOutput/find_records","value":{"message":"Found 1 Account: **Banti** (001jV00000MHZ7xQAH). See https://x.my.salesforce.com/001jV00000MHZ7xQAH"}}]}]}'
                    : '{"error":"boom"}');
            } else {
                res.setStatusCode(200);
                res.setBody('{"sessionId":"sess-1","messages":[{"type":"Inform","message":"Hi"}]}');
            }
            return res;
        }
    }

    private static String post(String action, Map<String, String> params, Boolean sign) {
        RestRequest req = new RestRequest();
        req.requestURI = '/twilio/voice/' + action;
        req.httpMethod = 'POST';
        for (String k : params.keySet()) {
            req.addParameter(k, params.get(k));
        }
        if (sign) {
            req.addHeader('X-Twilio-Signature', TwilioRequestValidator.computeSignature(BASE + '/' + action, params, TOKEN));
        }
        RestContext.request = req;
        RestContext.response = new RestResponse();
        VoicePhoneSettings.cached = null;
        TwilioVoiceResource.handle();
        return RestContext.response.responseBody == null ? '' : RestContext.response.responseBody.toString();
    }

    private static Map<String, String> callParams(String fromNumber) {
        return new Map<String, String>{ 'CallSid' => CALL_SID, 'From' => fromNumber, 'To' => '+15005550006', 'CallStatus' => 'in-progress' };
    }

    private static Map<String, String> speech(String text) {
        Map<String, String> p = callParams(CALLER);
        p.put('SpeechResult', text);
        p.put('Confidence', '0.9');
        return p;
    }

    // ---------------------------------------------------------------- incoming

    @IsTest
    static void incomingAllowedCallerGetsGreetingAndCallRecord() {
        String xml = post('incoming', callParams(CALLER), true);

        Assert.areEqual(200, RestContext.response.statusCode);
        Assert.isTrue(xml.contains('<Gather input="speech"'), xml);
        Assert.isTrue(xml.contains('action="' + BASE + '/speech?key=' + WEBHOOK_KEY + '"'), 'Gather must carry the key: ' + xml);
        Assert.isTrue(xml.contains('language="en-IN"'), xml);
        Voice_Call__c call = [SELECT From_Number__c, Status__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID];
        Assert.areEqual(CALLER, call.From_Number__c);
        Assert.areEqual('In Progress', call.Status__c);
    }

    @IsTest
    static void incomingUnknownCallerIsRejected() {
        String xml = post('incoming', callParams('+10000000000'), true);

        Assert.isTrue(xml.contains('<Reject'), xml);
        Assert.areEqual(0, [SELECT COUNT() FROM Voice_Call__c]);
    }

    @IsTest
    static void disabledSwitchTurnsCallsAway() {
        Voice_Phone_Settings__c s = Voice_Phone_Settings__c.getOrgDefaults();
        s.Phone_Agent_Enabled__c = false;
        update s;

        String xml = post('incoming', callParams(CALLER), true);

        Assert.isTrue(xml.contains('not available') && xml.contains('<Hangup/>'), xml);
        Assert.areEqual(0, [SELECT COUNT() FROM Voice_Call__c]);
    }

    @IsTest
    static void missingOrWrongSignatureIsForbidden() {
        post('incoming', callParams(CALLER), false);
        Assert.areEqual(403, RestContext.response.statusCode);

        Map<String, String> p = callParams(CALLER);
        RestRequest req = new RestRequest();
        req.requestURI = '/twilio/voice/incoming';
        for (String k : p.keySet()) {
            req.addParameter(k, p.get(k));
        }
        req.addHeader('X-Twilio-Signature', TwilioRequestValidator.computeSignature(BASE + '/incoming', p, 'wrong-token'));
        RestContext.request = req;
        RestContext.response = new RestResponse();
        TwilioVoiceResource.handle();
        Assert.areEqual(403, RestContext.response.statusCode);
        Assert.areEqual(0, [SELECT COUNT() FROM Voice_Call__c]);
    }

    // ---------------------------------------------------------------- webhook key (unsigned trial requests)

    private static String postRaw(String action, Map<String, String> params, String signature) {
        RestRequest req = new RestRequest();
        req.requestURI = '/twilio/voice/' + action;
        req.httpMethod = 'POST';
        for (String k : params.keySet()) {
            req.addParameter(k, params.get(k));
        }
        if (signature != null) {
            req.addHeader('X-Twilio-Signature', signature);
        }
        RestContext.request = req;
        RestContext.response = new RestResponse();
        VoicePhoneSettings.cached = null;
        TwilioVoiceResource.handle();
        return RestContext.response.responseBody == null ? '' : RestContext.response.responseBody.toString();
    }

    @IsTest
    static void unsignedRequestWithCorrectKeyIsAccepted() {
        Map<String, String> p = callParams(CALLER);
        p.put('key', WEBHOOK_KEY);
        String xml = postRaw('incoming', p, null);

        Assert.areEqual(200, RestContext.response.statusCode);
        Assert.isTrue(xml.contains('<Gather'), xml);
        Assert.areEqual(1, [SELECT COUNT() FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID]);
    }

    @IsTest
    static void unsignedRequestWithWrongKeyIsForbidden() {
        Map<String, String> p = callParams(CALLER);
        p.put('key', 'guessed-key');
        postRaw('incoming', p, null);

        Assert.areEqual(403, RestContext.response.statusCode);
        Assert.areEqual(0, [SELECT COUNT() FROM Voice_Call__c]);
    }

    @IsTest
    static void signedRequestWithKeyInUrlIsValidated() {
        Map<String, String> postParams = callParams(CALLER);
        String sig = TwilioRequestValidator.computeSignature(BASE + '/incoming?key=' + WEBHOOK_KEY, postParams, TOKEN);
        Map<String, String> all = postParams.clone();
        all.put('key', WEBHOOK_KEY);

        postRaw('incoming', all, sig);
        Assert.areEqual(200, RestContext.response.statusCode, 'valid signature over URL with key');

        Map<String, String> tampered = all.clone();
        tampered.put('From', '+14155550100');
        postRaw('incoming', tampered, sig);
        Assert.areEqual(403, RestContext.response.statusCode, 'a signature present must still be valid, key alone is not enough');
    }

    // ---------------------------------------------------------------- speech

    /** One caller turn as Twilio runs it: /speech answers "one moment" + Redirect, then /process asks the agent. */
    private static String turn(String text) {
        post('speech', speech(text), true);
        Test.startTest(); // separates the /speech DML from the /process callout, as two real requests are
        String xml = post('process', callParams(CALLER), true);
        Test.stopTest();
        return xml;
    }

    @IsTest
    static void speechAnswersAtOnceAndRedirectsToProcess() {
        AgentApiMock mock = new AgentApiMock();
        Test.setMock(HttpCalloutMock.class, mock);
        post('incoming', callParams(CALLER), true);

        String xml = post('speech', speech('Find account Banti'), true);

        Assert.areEqual(0, mock.calls.size(), 'the agent is called in /process, not /speech: ' + mock.calls);
        Assert.isTrue(xml.contains(TwilioVoiceResource.FILLERS[0]), xml);
        Assert.isTrue(xml.contains('<Redirect method="POST">' + BASE + '/process?key=' + WEBHOOK_KEY + '</Redirect>'), xml);
        Assert.areEqual('Find account Banti', [SELECT Pending_Speech__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID].Pending_Speech__c);

        Test.startTest();
        String again = post('process', callParams(CALLER), true);
        Assert.isTrue(again.contains('Found 1 Account'), again);
        String retried = post('process', callParams(CALLER), true);
        Test.stopTest();
        Assert.isTrue(retried.contains('<Gather') && !retried.contains('Found 1 Account'), 'a repeated /process only listens: ' + retried);
    }

    @IsTest
    static void speechGoesToAgentAndReplyIsSpoken() {
        AgentApiMock mock = new AgentApiMock();
        Test.setMock(HttpCalloutMock.class, mock);
        post('incoming', callParams(CALLER), true);

        String xml = turn('Find account Banti');

        Assert.isTrue(xml.contains('Found 1 Account: Banti.'), xml);
        Assert.isFalse(xml.contains('001jV00000MHZ7xQAH'), 'Record Ids and links must not be spoken: ' + xml);
        Assert.isTrue(xml.contains('<Gather'), xml);
        Assert.areEqual(2, mock.calls.size(), 'session start + message: ' + mock.calls);
        Assert.isTrue(mock.calls[0].endsWith('/agents/0XxjV000000p2vpSAA/sessions'), mock.calls[0]);
        Assert.isTrue(mock.calls[1].endsWith('/sessions/sess-1/messages'), mock.calls[1]);

        Voice_Call__c call = [SELECT Agent_Session_Id__c, Sequence__c, Transcript__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID];
        Assert.areEqual('sess-1', call.Agent_Session_Id__c);
        Assert.areEqual(1, call.Sequence__c);
        Assert.isTrue(call.Transcript__c.contains('Caller: Find account Banti'), call.Transcript__c);
    }

    @IsTest
    static void laterTurnReusesSessionAndIncrementsSequence() {
        AgentApiMock mock = new AgentApiMock();
        Test.setMock(HttpCalloutMock.class, mock);
        insert new Voice_Call__c(Call_Sid__c = CALL_SID, From_Number__c = CALLER, Agent_Session_Id__c = 'sess-5', Sequence__c = 3, Status__c = 'In Progress');

        turn('And find lead Ravi');

        Assert.areEqual(1, mock.calls.size(), 'no new session: ' + mock.calls);
        Assert.isTrue(mock.calls[0].endsWith('/sessions/sess-5/messages'), mock.calls[0]);
        Assert.areEqual(4, [SELECT Sequence__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID].Sequence__c);
    }

    @IsTest
    static void agentErrorIsLoggedAndCallerCanRetry() {
        AgentApiMock mock = new AgentApiMock();
        mock.messageStatus = 500;
        Test.setMock(HttpCalloutMock.class, mock);

        String xml = turn('Create a lead');

        Assert.isTrue(xml.contains('something went wrong') && xml.contains('<Gather'), xml);
        Voice_Call__c call = [SELECT Last_Error__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID];
        Assert.isTrue(call.Last_Error__c.contains('Agent API 500'), call.Last_Error__c);
    }

    @IsTest
    static void goodbyeEndsSessionAndHangsUp() {
        AgentApiMock mock = new AgentApiMock();
        Test.setMock(HttpCalloutMock.class, mock);
        insert new Voice_Call__c(Call_Sid__c = CALL_SID, From_Number__c = CALLER, Agent_Session_Id__c = 'sess-9', Status__c = 'In Progress');

        Test.startTest();
        String xml = post('speech', speech('Okay thanks, bye.'), true);
        Test.stopTest();

        Assert.isTrue(xml.contains('<Hangup/>'), xml);
        Assert.areEqual(1, mock.calls.size(), String.valueOf(mock.calls));
        Assert.isTrue(mock.calls[0].startsWith('DELETE') && mock.calls[0].endsWith('/sessions/sess-9'), mock.calls[0]);
        Assert.areEqual('Completed', [SELECT Status__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID].Status__c);
    }

    @IsTest
    static void silenceTwiceHangsUp() {
        String first = post('speech', speech(''), true);
        String second = post('speech', speech(''), true);

        Assert.isTrue(first.contains('did not catch') && first.contains('<Gather'), first);
        Assert.isTrue(second.contains('<Hangup/>'), second);
    }

    @IsTest
    static void unknownCallerCannotUseSpeechEndpoint() {
        Map<String, String> p = speech('Delete everything');
        p.put('From', '+10000000000');
        String xml = post('speech', p, true);

        Assert.isTrue(xml.contains('<Hangup/>'), xml);
        Assert.areEqual(0, [SELECT COUNT() FROM Voice_Call__c]);
    }

    // ---------------------------------------------------------------- status

    @IsTest
    static void completedStatusEndsOpenSession() {
        AgentApiMock mock = new AgentApiMock();
        Test.setMock(HttpCalloutMock.class, mock);
        insert new Voice_Call__c(Call_Sid__c = CALL_SID, From_Number__c = CALLER, Agent_Session_Id__c = 'sess-7', Status__c = 'In Progress');
        Map<String, String> p = callParams(CALLER);
        p.put('CallStatus', 'completed');

        Test.startTest();
        post('status', p, true);
        Test.stopTest();

        Assert.areEqual(200, RestContext.response.statusCode);
        Assert.areEqual('Completed', [SELECT Status__c FROM Voice_Call__c WHERE Call_Sid__c = :CALL_SID].Status__c);
        Assert.isTrue(mock.calls[0].startsWith('DELETE'), mock.calls[0]);
    }

    // ---------------------------------------------------------------- units

    @IsTest
    static void signatureMatchesTwilioAlgorithm() {
        // Example from Twilio's webhook security docs.
        Map<String, String> p = new Map<String, String>{
            'CallSid' => 'CA1234567890ABCDE', 'Caller' => '+12349013030', 'Digits' => '1234',
            'From' => '+12349013030', 'To' => '+18005551212'
        };
        String url = 'https://mycompany.com/myapp.php?foo=1&bar=2';
        String sig = TwilioRequestValidator.computeSignature(url, p, '12345');
        Assert.isTrue(TwilioRequestValidator.isValid(url, p, sig, '12345'));
        Assert.isFalse(TwilioRequestValidator.isValid(url, p, sig, '54321'));
        p.put('Digits', '9999');
        Assert.isFalse(TwilioRequestValidator.isValid(url, p, sig, '12345'), 'tampered params must fail');
    }

    @IsTest
    static void goodbyeDetectionAndSpeechCleanup() {
        Assert.isTrue(TwilioVoiceResource.isGoodbye('Bye!'));
        Assert.isTrue(TwilioVoiceResource.isGoodbye('ok thank you, goodbye'));
        Assert.isTrue(TwilioVoiceResource.isGoodbye('That\'s all'));
        Assert.isFalse(TwilioVoiceResource.isGoodbye('Find account Byers'));
        Assert.areEqual('Updated Acme.', TwilioVoiceResource.forSpeech('Updated **Acme** (001jV00000MHZ7xQAH). https://a.b/c'));
        // Seen on a real call: "✅ Account created: agent force URLRedacted"
        Assert.areEqual('Account created: agent force', TwilioVoiceResource.forSpeech('✅ Account created: agent force URLRedacted'));
        Assert.isTrue(TwilioVoiceResource.isRecordingNotice('Please call will be recorded.'));
        Assert.isTrue(TwilioVoiceResource.isRecordingNotice('This call is being recorded'));
        Assert.isFalse(TwilioVoiceResource.isRecordingNotice('Create a lead called Ravi'));
    }

    @IsTest
    static void recordingNoticeIsIgnoredWithoutCallingAgent() {
        AgentApiMock mock = new AgentApiMock();
        Test.setMock(HttpCalloutMock.class, mock);

        String xml = post('speech', speech('Please call will be recorded.'), true);

        Assert.areEqual(0, mock.calls.size(), 'agent must not be called: ' + mock.calls);
        Assert.isTrue(xml.contains('<Gather') && !xml.contains('<Say'), 'keep listening silently: ' + xml);
        Assert.isTrue(xml.contains('speechTimeout="2"') && xml.contains('hints="my name is, my phone number is'), xml);
    }
}
