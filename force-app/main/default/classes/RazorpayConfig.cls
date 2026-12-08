/**
 * Reads Razorpay settings from the protected Custom Metadata record Razorpay_Config.Default.
 * No secrets live in code: API keys sit in the "Razorpay" External Credential,
 * the webhook secret in Razorpay_Config__mdt.Webhook_Secret__c.
 */
public without sharing class RazorpayConfig {
    public static final String RECORD_NAME = 'Default';
    public static final String DEFAULT_NAMED_CREDENTIAL = 'Razorpay';
    public static final Integer DEFAULT_EXPIRY_DAYS = 7;

    @TestVisible
    private static Razorpay_Config__mdt testOverride;
    private static Razorpay_Config__mdt cached;

    public static Razorpay_Config__mdt get() {
        if (testOverride != null) {
            return testOverride;
        }
        if (cached == null) {
            cached = Razorpay_Config__mdt.getInstance(RECORD_NAME);
            if (cached == null) {
                cached = new Razorpay_Config__mdt();
            }
        }
        return cached;
    }

    public static String webhookSecret() {
        return get().Webhook_Secret__c;
    }

    /** Stage to set on the Opportunity when fully paid; null means "leave the stage alone". */
    public static String wonStage() {
        String stage = get().Won_Stage__c;
        return String.isBlank(stage) ? null : stage.trim();
    }

    public static String namedCredential() {
        String nc = get().Named_Credential__c;
        return String.isBlank(nc) ? DEFAULT_NAMED_CREDENTIAL : nc.trim();
    }

    public static Integer defaultExpiryDays() {
        Decimal days = get().Default_Expiry_Days__c;
        return (days == null || days < 1) ? DEFAULT_EXPIRY_DAYS : days.intValue();
    }
}
