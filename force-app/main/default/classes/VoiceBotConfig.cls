/**
 * Reads bot settings from Custom Metadata: Voice_Bot_Config__mdt, record "Default".
 */
public without sharing class VoiceBotConfig {

    public class VoiceBotException extends Exception {}

    private static Voice_Bot_Config__mdt cached;

    public static Voice_Bot_Config__mdt get() {
        if (cached == null) {
            cached = Voice_Bot_Config__mdt.getInstance('Default');
            if (cached == null) {
                throw new VoiceBotException('Custom Metadata record Voice_Bot_Config__mdt "Default" is missing.');
            }
        }
        return cached;
    }

    /** Only chat ids listed (comma separated) in Allowed_Chat_Ids__c may use the bot. */
    public static Boolean isAllowedChat(String chatId) {
        String allowed = get().Allowed_Chat_Ids__c;
        if (String.isBlank(allowed) || String.isBlank(chatId)) {
            return false;
        }
        for (String allowedId : allowed.split(',')) {
            if (allowedId.trim().equals(chatId)) {
                return true;
            }
        }
        return false;
    }

    public static String chatModel() {
        String model = get().Groq_Chat_Model__c;
        return String.isBlank(model) ? 'llama-3.3-70b-versatile' : model.trim();
    }

    public static Id defaultOwnerId() {
        String ownerId = get().Default_Owner_Id__c;
        return String.isBlank(ownerId) ? null : Id.valueOf(ownerId.trim());
    }
}
