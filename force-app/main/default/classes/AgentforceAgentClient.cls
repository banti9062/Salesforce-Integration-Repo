/**
 * Minimal Agentforce Agent API client (synchronous messages).
 * Auth: Named Credential Agentforce_Agent_API (OAuth client credentials
 * from the "Voice Phone Agent" External Client App).
 *
 *   start   POST   /einstein/ai-agent/v1/agents/{agentId}/sessions
 *   send    POST   /einstein/ai-agent/v1/sessions/{sessionId}/messages
 *   end     DELETE /einstein/ai-agent/v1/sessions/{sessionId}
 */
public without sharing class AgentforceAgentClient {

    public class AgentApiException extends Exception {}

    public class Session {
        public String sessionId;
        public String welcome;
    }

    private static final String BASE = 'callout:Agentforce_Agent_API/einstein/ai-agent/v1';
    // Twilio waits at most 15 s for our TwiML, so keep each call short.
    // Measured: session start ~1 s, message ~3.5-4 s (first call after idle can be slower).
    private static final Integer START_TIMEOUT_MS = 3000;
    private static final Integer MESSAGE_TIMEOUT_MS = 11000;

    /** Accepts an agent API name or an 0Xx BotDefinition Id. */
    public static Id resolveAgentId(String agentApiNameOrId) {
        if (agentApiNameOrId != null && agentApiNameOrId.startsWith('0Xx')) {
            return Id.valueOf(agentApiNameOrId);
        }
        List<BotDefinition> bots = [
            SELECT Id FROM BotDefinition WHERE DeveloperName = :agentApiNameOrId LIMIT 1
        ];
        if (bots.isEmpty()) {
            throw new AgentApiException('Agent "' + agentApiNameOrId + '" was not found.');
        }
        return bots[0].Id;
    }

    public static Session startSession(Id agentId, String externalKey, Boolean bypassUser) {
        Map<String, Object> body = new Map<String, Object>{
            'externalSessionKey' => externalKey,
            'instanceConfig' => new Map<String, Object>{ 'endpoint' => URL.getOrgDomainUrl().toExternalForm() },
            'streamingCapabilities' => new Map<String, Object>{ 'chunkTypes' => new List<String>{ 'Text' } },
            'bypassUser' => bypassUser
        };
        Map<String, Object> res = send('POST', BASE + '/agents/' + agentId + '/sessions', body, START_TIMEOUT_MS);
        Session s = new Session();
        s.sessionId = (String) res.get('sessionId');
        s.welcome = joinMessages(res.get('messages'));
        if (String.isBlank(s.sessionId)) {
            throw new AgentApiException('Agent API returned no session id.');
        }
        return s;
    }

    public static String sendMessage(String sessionId, Integer sequenceId, String text) {
        Map<String, Object> body = new Map<String, Object>{
            'message' => new Map<String, Object>{
                'sequenceId' => sequenceId,
                'type' => 'Text',
                'text' => text
            }
        };
        Map<String, Object> res = send('POST', BASE + '/sessions/' + sessionId + '/messages', body, MESSAGE_TIMEOUT_MS);
        return joinMessages(res.get('messages'));
    }

    public static void endSession(String sessionId) {
        HttpRequest req = new HttpRequest();
        req.setMethod('DELETE');
        req.setEndpoint(BASE + '/sessions/' + sessionId);
        req.setHeader('x-session-end-reason', 'UserRequest');
        req.setTimeout(START_TIMEOUT_MS);
        new Http().send(req); // best effort; sessions also time out on their own
    }

    private static Map<String, Object> send(String method, String endpoint, Map<String, Object> body, Integer timeoutMs) {
        HttpRequest req = new HttpRequest();
        req.setMethod(method);
        req.setEndpoint(endpoint);
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(timeoutMs);
        req.setBody(JSON.serialize(body));
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() > 299) {
            throw new AgentApiException('Agent API ' + res.getStatusCode() + ': ' + res.getBody().left(500));
        }
        return (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    }

    /**
     * Agent text plus each action's own "message" output. The agent's text is
     * often only "Here is the Account I found."; the details live in
     * messages[].result[].value.message, which a phone caller cannot see.
     */
    @TestVisible
    private static String joinMessages(Object raw) {
        List<String> parts = new List<String>();
        if (raw instanceof List<Object>) {
            for (Object o : (List<Object>) raw) {
                if (!(o instanceof Map<String, Object>)) {
                    continue;
                }
                Map<String, Object> msg = (Map<String, Object>) o;
                addPart(parts, msg.get('message'));
                if (msg.get('result') instanceof List<Object>) {
                    for (Object r : (List<Object>) msg.get('result')) {
                        if (r instanceof Map<String, Object> && ((Map<String, Object>) r).get('value') instanceof Map<String, Object>) {
                            addPart(parts, ((Map<String, Object>) ((Map<String, Object>) r).get('value')).get('message'));
                        }
                    }
                }
            }
        }
        return String.join(parts, ' ');
    }

    private static void addPart(List<String> parts, Object value) {
        String s = value == null ? '' : String.valueOf(value).trim();
        if (String.isNotBlank(s) && !parts.contains(s)) {
            parts.add(s);
        }
    }
}
