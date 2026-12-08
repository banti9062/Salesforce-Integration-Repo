/**
 * Handles Razorpay_Event__e (published by RazorpayWebhookResource).
 * Runs as Automated Process, so the DML happens here and not as the Site guest user.
 */
public without sharing class RazorpayEventHandler {
    public static void handle(List<Razorpay_Event__e> events) {
        List<PaymentLinkUpdater.LinkUpdate> updates = new List<PaymentLinkUpdater.LinkUpdate>();
        for (Razorpay_Event__e e : events) {
            PaymentLinkUpdater.LinkUpdate u = new PaymentLinkUpdater.LinkUpdate();
            u.eventId = e.Event_Id__c;
            u.linkId = e.Link_Id__c;
            u.referenceId = e.Reference_Id__c;
            u.razorpayStatus = statusFor(e);
            u.linkAmountPaise = e.Link_Amount__c == null ? null : e.Link_Amount__c.longValue();
            u.amountPaidPaise = e.Amount_Paid__c == null ? null : e.Amount_Paid__c.longValue();
            u.paymentId = e.Payment_Id__c;
            u.paidAtUnix = e.Paid_At_Unix__c == null ? null : e.Paid_At_Unix__c.longValue();
            updates.add(u);
        }
        PaymentLinkUpdater.Result r = PaymentLinkUpdater.apply(updates);
        for (String m : r.messages) {
            System.debug(LoggingLevel.WARN, 'Razorpay event: ' + m);
        }
    }

    /** The event type is authoritative; the entity status is the fallback. */
    private static String statusFor(Razorpay_Event__e e) {
        switch on e.Event_Type__c {
            when 'payment_link.paid' {
                return 'paid';
            }
            when 'payment_link.partially_paid' {
                return 'partially_paid';
            }
            when 'payment_link.cancelled' {
                return 'cancelled';
            }
            when 'payment_link.expired' {
                return 'expired';
            }
            when else {
                return e.Link_Status__c;
            }
        }
    }
}
