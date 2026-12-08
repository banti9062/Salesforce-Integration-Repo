/**
 * Safety net for missed webhooks: re-fetches every active link from Razorpay
 * (GET /v1/payment_links/{id}) and applies any change.
 *
 * Schedule nightly at 02:00 (run once, from Anonymous Apex):
 *   RazorpayLinkRefreshBatch.scheduleNightly();
 * The scheduling user needs the "Razorpay Payment Links" permission set (credential access).
 */
public with sharing class RazorpayLinkRefreshBatch implements Database.Batchable<SObject>, Database.AllowsCallouts, Schedulable {
    public static final String JOB_NAME = 'Razorpay Payment Link Refresh (nightly)';
    public static final String CRON = '0 0 2 * * ?';
    public static final Integer SCOPE = 50; // 1 callout per link, max 100 per transaction

    public static Id scheduleNightly() {
        return System.schedule(JOB_NAME, CRON, new RazorpayLinkRefreshBatch());
    }

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new RazorpayLinkRefreshBatch(), SCOPE);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        Set<String> active = RazorpayService.ACTIVE_STATUSES;
        return Database.getQueryLocator(
            [SELECT Id, Razorpay_Link_Id__c FROM Payment_Link__c WHERE Status__c IN :active AND Razorpay_Link_Id__c != NULL]
        );
    }

    public void execute(Database.BatchableContext bc, List<Payment_Link__c> scope) {
        // All callouts first, then one round of DML.
        List<PaymentLinkUpdater.LinkUpdate> updates = new List<PaymentLinkUpdater.LinkUpdate>();
        for (Payment_Link__c pl : scope) {
            try {
                updates.add(PaymentLinkUpdater.fromLinkEntity(RazorpayService.fetchPaymentLink(pl.Razorpay_Link_Id__c), null));
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Refresh failed for ' + pl.Razorpay_Link_Id__c + ': ' + e.getMessage());
            }
        }
        PaymentLinkUpdater.apply(updates);
    }

    public void finish(Database.BatchableContext bc) {
    }
}
