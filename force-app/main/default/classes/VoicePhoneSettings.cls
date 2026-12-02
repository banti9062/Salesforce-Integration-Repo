/**
 * Reads Voice_Phone_Settings__c (org default) with safe defaults.
 * Edit in Setup > Custom Settings > Voice Phone Settings > Manage.
 */
public without sharing class VoicePhoneSettings {

    public static final String DEFAULT_AGENT = 'Voice_CRM_Agent';
    public static final String DEFAULT_LANGUAGE = 'en-IN';

    @TestVisible
    private static Voice_Phone_Settings__c cached;

    public static Voice_Phone_Settings__c get() {
        if (cached == null) {
            cached = Voice_Phone_Settings__c.getOrgDefaults();
            if (cached == null) {
                cached = new Voice_Phone_Settings__c();
            }
        }
        return cached;
    }

    public static Boolean isEnabled() {
        return get().Phone_Agent_Enabled__c == true;
    }

    public static Boolean validateSignature() {
        // Unsaved org defaults come back with null checkboxes: treat as "on".
        return get().Validate_Signature__c != false;
    }

    public static Boolean bypassAgentUser() {
        return get().Bypass_Agent_User__c == true;
    }

    public static String agentApiName() {
        String v = get().Agent_Api_Name__c;
        return String.isBlank(v) ? DEFAULT_AGENT : v.trim();
    }

    public static String language() {
        String v = get().Speech_Language__c;
        return String.isBlank(v) ? DEFAULT_LANGUAGE : v.trim();
    }

    public static String webhookBaseUrl() {
        String v = get().Webhook_Base_Url__c;
        return String.isBlank(v) ? null : v.trim().removeEnd('/');
    }

    public static String webhookKey() {
        String v = get().Webhook_Key__c;
        return String.isBlank(v) ? null : v.trim();
    }

    public static String twilioAuthToken() {
        String v = get().Twilio_Auth_Token__c;
        return String.isBlank(v) ? null : v.trim();
    }

    /** Exact match on digits and leading +, ignoring spaces and dashes. */
    public static Boolean isAllowedCaller(String fromNumber) {
        String allowed = get().Allowed_Callers__c;
        if (String.isBlank(allowed) || String.isBlank(fromNumber)) {
            return false;
        }
        String caller = normalize(fromNumber);
        for (String n : allowed.split(',')) {
            if (normalize(n) == caller) {
                return true;
            }
        }
        return false;
    }

    private static String normalize(String n) {
        return n == null ? '' : n.replaceAll('[^0-9+]', '');
    }
}
