/**
 * The only class that talks to VoiceCommandExecutor.
 *
 * The Agentforce actions build the same kind of command the Groq LLM produces
 * for the Telegram bot, then hand it to the executor through this adapter.
 * If VoiceCommandExecutor's API is different from what is assumed below, only
 * this file changes (see HANDOFF.md, step 2).
 *
 * Commands sent by the actions:
 *   create : {action:'create', object:'Lead', fields:{...}}
 *   find   : {action:'find',   object:'Lead', searchText:'Ravi', limit:5}
 *   update : {action:'update', object:'Lead', recordId:'00Q...', fields:{...}}
 *
 * Every command also carries confirmed:true. In Agentforce, the agent asks for
 * confirmation before the update action runs, so the executor must apply the
 * change directly instead of parking it and waiting for a Telegram "YES".
 */
public with sharing class VoiceAgentExecutorAdapter {

    public class Result {
        public Boolean success = false;
        public String message;
        public Id recordId;
        public List<SObject> records = new List<SObject>();
    }

    public static Result run(Map<String, Object> command) {
        command.put('confirmed', true);

        // ---------------------------------------------------------------
        // WIRE-UP POINT. Replace this block so that it calls the real
        // VoiceCommandExecutor API and fills in a Result.
        // Assumed here: a static execute(String commandJson) method that
        // returns a JSON string with success, message, recordId, records.
        // ---------------------------------------------------------------
        String rawJson = VoiceCommandExecutor.execute(JSON.serialize(command));
        return parse(rawJson, (String) command.get('object'));
    }

    @TestVisible
    private static Result parse(String rawJson, String objectName) {
        Result res = new Result();
        Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(rawJson);
        res.success = raw.get('success') == true;
        res.message = (String) raw.get('message');
        if (raw.get('recordId') != null) {
            res.recordId = Id.valueOf((String) raw.get('recordId'));
        }
        if (raw.get('records') instanceof List<Object>) {
            res.records = (List<SObject>) JSON.deserialize(
                JSON.serialize(raw.get('records')),
                Type.forName('List<' + objectName + '>')
            );
        }
        return res;
    }
}
