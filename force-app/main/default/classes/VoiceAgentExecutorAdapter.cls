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
 * How each action maps onto the real executor:
 *   create -> VoiceCommandExecutor.run(json)          (same path as Telegram)
 *   update -> VoiceCommandExecutor.executeConfirmed(json, recordId)
 *             This is the executor's existing "user already said YES" path.
 *             Agentforce asks for confirmation before the action runs, so the
 *             change is applied directly. run() is not used for update,
 *             because it only prepares the change and waits for a Telegram YES.
 *   find   -> SOSL here (IN NAME FIELDS, WITH USER_MODE). The executor has no
 *             find that returns records; its "read" returns only display text.
 *
 * The executor throws VoiceBotConfig.VoiceBotException (or a DmlException)
 * when something is wrong. Those become success=false plus the message.
 */
public with sharing class VoiceAgentExecutorAdapter {

    private static final Integer MAX_FIND = 20;

    public class Result {
        public Boolean success = false;
        public String message;
        public Id recordId;
        public List<SObject> records = new List<SObject>();
    }

    public static Result run(Map<String, Object> command) {
        Result res = new Result();
        String action = String.valueOf(command.get('action'));
        String objectName = String.valueOf(command.get('object'));
        try {
            // The executor's whitelist decides which objects are allowed.
            if (!VoiceCommandExecutor.ALLOWED.containsKey(objectName)) {
                throw new VoiceBotConfig.VoiceBotException('Object "' + objectName + '" is not allowed for voice commands.');
            }
            if (action == 'create') {
                VoiceCommandExecutor.Result r = VoiceCommandExecutor.run(JSON.serialize(command));
                res.success = r.status == 'Done' && String.isNotBlank(r.recordId);
                res.message = r.message;
                res.recordId = String.isBlank(r.recordId) ? null : Id.valueOf(r.recordId);
            } else if (action == 'update') {
                String recordId = String.valueOf(command.get('recordId'));
                Map<String, Object> exec = new Map<String, Object>{
                    'action' => 'update',
                    'object' => objectName,
                    'fields' => command.get('fields')
                };
                res.message = VoiceCommandExecutor.executeConfirmed(JSON.serialize(exec), recordId);
                res.recordId = Id.valueOf(recordId);
                res.success = true;
            } else if (action == 'find') {
                res.records = find(objectName, String.valueOf(command.get('searchText')), (Integer) command.get('limit'));
                res.success = true;
            } else {
                throw new VoiceBotConfig.VoiceBotException('Unsupported action: ' + action);
            }
        } catch (VoiceBotConfig.VoiceBotException e) {
            res.success = false;
            res.message = e.getMessage();
        } catch (DmlException e) {
            res.success = false;
            res.message = e.getDmlMessage(0);
        }
        return res;
    }

    /** Name search in the running user's context. Returns Id and Name. */
    private static List<SObject> find(String objectName, String searchText, Integer maxResults) {
        Integer lim = (maxResults == null || maxResults < 1) ? 5 : Math.min(maxResults, MAX_FIND);
        String sosl = 'FIND \'' + escapeSosl(searchText) + '\' IN NAME FIELDS'
            + ' RETURNING ' + objectName + '(Id, Name ORDER BY Name LIMIT ' + lim + ')'
            + ' WITH USER_MODE LIMIT ' + lim;
        return Search.query(sosl)[0];
    }

    /** Escapes SOSL reserved characters so user text is searched literally. */
    @TestVisible
    private static String escapeSosl(String text) {
        String s = text == null ? '' : text.trim();
        String out = '';
        for (Integer i = 0; i < s.length(); i++) {
            String ch = s.substring(i, i + 1);
            if ('?&|!{}[]()^~*:\\"\'+-'.contains(ch)) {
                out += '\\';
            }
            out += ch;
        }
        return out;
    }
}
