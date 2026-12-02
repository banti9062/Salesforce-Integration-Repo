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
            if (action == 'create' || action == 'update') {
                checkAccess(action, objectName, (Map<String, Object>) command.get('fields'), String.valueOf(command.get('recordId')));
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

    /**
     * VoiceCommandExecutor writes in system mode (it is shared with the
     * Telegram bot, which runs as the Site guest user). For Agentforce the
     * running user is a real person, so check their own permissions first:
     * object create/edit, field create/edit, and record-level edit access.
     */
    @TestVisible
    private static void checkAccess(String action, String objectName, Map<String, Object> fields, String recordId) {
        Schema.DescribeSObjectResult objDescribe = Schema.getGlobalDescribe().get(objectName).getDescribe();
        Boolean isCreate = action == 'create';

        if (isCreate ? !objDescribe.isCreateable() : !objDescribe.isUpdateable()) {
            throw new VoiceBotConfig.VoiceBotException(
                'You do not have permission to ' + (isCreate ? 'create' : 'edit') + ' ' + objectName + ' records.');
        }

        Map<String, Schema.SObjectField> fieldMap = objDescribe.fields.getMap();
        List<String> denied = new List<String>();
        for (String key : (fields == null ? new Set<String>() : fields.keySet())) {
            List<String> toCheck = new List<String>{ key };
            // The executor splits "Name" on Lead/Contact into FirstName + LastName.
            if (key.equalsIgnoreCase('Name') && (objectName == 'Lead' || objectName == 'Contact')) {
                toCheck = new List<String>{ 'FirstName', 'LastName' };
            }
            for (String f : toCheck) {
                Schema.SObjectField field = fieldMap.get(f.toLowerCase());
                if (field == null) {
                    continue; // unknown fields are rejected by the executor's whitelist
                }
                Schema.DescribeFieldResult fd = field.getDescribe();
                if (isCreate ? !fd.isCreateable() : !fd.isUpdateable()) {
                    denied.add(fd.getName());
                }
            }
        }
        if (!denied.isEmpty()) {
            throw new VoiceBotConfig.VoiceBotException(
                'You do not have permission to set these ' + objectName + ' fields: ' + String.join(denied, ', ') + '.');
        }

        if (!isCreate) {
            List<UserRecordAccess> access = [
                SELECT RecordId, HasEditAccess
                FROM UserRecordAccess
                WHERE UserId = :UserInfo.getUserId() AND RecordId = :recordId
            ];
            if (access.isEmpty() || !access[0].HasEditAccess) {
                throw new VoiceBotConfig.VoiceBotException('You do not have access to edit this ' + objectName + '.');
            }
        }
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
