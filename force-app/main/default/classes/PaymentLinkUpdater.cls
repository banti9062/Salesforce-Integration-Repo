/**
 * Applies Razorpay status changes to Payment_Link__c and the parent Opportunity.
 * Shared by the Platform Event handler (webhook), the Refresh Status action, Cancel, and the nightly batch.
 *
 * Runs without sharing because the Platform Event trigger runs as Automated Process.
 * The Site guest user never reaches this class directly.
 */
public without sharing class PaymentLinkUpdater {
    /** Normalised status change, from either a webhook event or a GET /v1/payment_links/{id}. */
    public class LinkUpdate {
        public String eventId; // x-razorpay-event-id (null for refresh/cancel)
        public String linkId; // plink_xxx
        public String referenceId;
        public String razorpayStatus; // created | partially_paid | paid | cancelled | expired
        public Long linkAmountPaise;
        public Long amountPaidPaise;
        public String paymentId;
        public Long paidAtUnix;
    }

    public class Result {
        public Integer updated = 0;
        public Integer skipped = 0;
        public List<String> messages = new List<String>();
    }

    private static final Map<String, String> STATUS_MAP = new Map<String, String>{
        'created' => 'Created',
        'issued' => 'Created',
        'partially_paid' => 'Partially Paid',
        'paid' => 'Paid',
        'cancelled' => 'Cancelled',
        'expired' => 'Expired'
    };

    public static String mapStatus(String razorpayStatus, String fallback) {
        String s = razorpayStatus == null ? null : STATUS_MAP.get(razorpayStatus.toLowerCase());
        return s == null ? fallback : s;
    }

    /** Builds a LinkUpdate from a payment_link entity (API response or webhook payload.payment_link.entity). */
    public static LinkUpdate fromLinkEntity(Map<String, Object> link, Map<String, Object> payment) {
        LinkUpdate u = new LinkUpdate();
        u.linkId = (String) link.get('id');
        u.referenceId = (String) link.get('reference_id');
        u.razorpayStatus = (String) link.get('status');
        u.linkAmountPaise = RazorpayService.toLong(link.get('amount'));
        u.amountPaidPaise = RazorpayService.toLong(link.get('amount_paid'));
        if (payment != null) {
            u.paymentId = (String) payment.get('id');
            u.paidAtUnix = RazorpayService.toLong(payment.get('created_at'));
        } else if (link.get('payments') instanceof List<Object>) {
            // GET response: payments = [{payment_id, amount, created_at, status}, ...]; use the latest captured one.
            for (Object o : (List<Object>) link.get('payments')) {
                Map<String, Object> p = (Map<String, Object>) o;
                String st = (String) p.get('status');
                if (st == null || st == 'captured') {
                    u.paymentId = (String) p.get('payment_id');
                    u.paidAtUnix = RazorpayService.toLong(p.get('created_at'));
                }
            }
        }
        return u;
    }

    public static Result apply(List<LinkUpdate> updates) {
        Result result = new Result();
        Set<String> linkIds = new Set<String>();
        for (LinkUpdate u : updates) {
            if (u != null && String.isNotBlank(u.linkId)) {
                linkIds.add(u.linkId);
            }
        }
        if (linkIds.isEmpty()) {
            return result;
        }

        Map<String, Payment_Link__c> byLinkId = new Map<String, Payment_Link__c>();
        for (Payment_Link__c pl : [
            SELECT Id, Name, Razorpay_Link_Id__c, Reference_Id__c, Amount__c, Amount_Paid__c, Status__c, Razorpay_Payment_Id__c,
                Paid_At__c, Last_Event_Id__c, Opportunity__c, Opportunity__r.OwnerId
            FROM Payment_Link__c
            WHERE Razorpay_Link_Id__c IN :linkIds
            FOR UPDATE
        ]) {
            byLinkId.put(pl.Razorpay_Link_Id__c, pl);
        }

        Map<Id, Payment_Link__c> changed = new Map<Id, Payment_Link__c>();
        Map<Id, Payment_Link__c> newlyPaid = new Map<Id, Payment_Link__c>();
        Set<Id> partialOpps = new Set<Id>();
        Set<String> seenEvents = new Set<String>();
        List<Task> tasks = new List<Task>();

        for (LinkUpdate u : updates) {
            Payment_Link__c pl = u == null ? null : byLinkId.get(u.linkId);
            if (pl == null) {
                result.skipped++;
                result.messages.add('Unknown payment link ' + (u == null ? null : u.linkId));
                continue;
            }
            // Duplicate delivery of the same webhook.
            if (u.eventId != null && (u.eventId == pl.Last_Event_Id__c || seenEvents.contains(u.eventId))) {
                result.skipped++;
                result.messages.add('Duplicate event ' + u.eventId);
                continue;
            }
            if (u.eventId != null) {
                seenEvents.add(u.eventId);
            }
            // Integrity check: the event must match what we created.
            Long expectedPaise = RazorpayService.toPaise(pl.Amount__c);
            Boolean amountMismatch = u.linkAmountPaise != null && expectedPaise != null && u.linkAmountPaise != expectedPaise;
            Boolean refMismatch = String.isNotBlank(u.referenceId) && String.isNotBlank(pl.Reference_Id__c) && u.referenceId != pl.Reference_Id__c;
            if (amountMismatch || refMismatch) {
                result.skipped++;
                String msg =
                    'Razorpay data for ' + pl.Name + ' does not match Salesforce (link amount ' + u.linkAmountPaise + ' paise vs ' + expectedPaise +
                    ', reference ' + u.referenceId + ' vs ' + pl.Reference_Id__c + '). No changes were made.';
                result.messages.add(msg);
                tasks.add(
                    new Task(
                        Subject = 'Review Razorpay payment link ' + pl.Name + ': data mismatch',
                        Description = msg,
                        WhatId = pl.Opportunity__c,
                        OwnerId = pl.Opportunity__r.OwnerId,
                        Priority = 'High',
                        Status = 'Not Started',
                        ActivityDate = Date.today()
                    )
                );
                continue;
            }

            String newStatus = mapStatus(u.razorpayStatus, null);
            if (newStatus == null) {
                result.skipped++;
                continue;
            }
            // Never move backwards from Paid (late / out-of-order events).
            if (pl.Status__c == 'Paid' && newStatus != 'Paid') {
                result.skipped++;
                if (u.eventId != null) {
                    pl.Last_Event_Id__c = u.eventId;
                    changed.put(pl.Id, pl);
                }
                continue;
            }

            Boolean wasPaid = pl.Status__c == 'Paid';
            Decimal oldPaid = pl.Amount_Paid__c;
            String oldStatus = pl.Status__c;

            pl.Status__c = newStatus;
            if (u.amountPaidPaise != null) {
                pl.Amount_Paid__c = RazorpayService.fromPaise(u.amountPaidPaise);
            }
            if (String.isNotBlank(u.paymentId)) {
                pl.Razorpay_Payment_Id__c = u.paymentId;
            }
            if (newStatus == 'Paid' && (pl.Amount_Paid__c == null || pl.Amount_Paid__c == 0)) {
                pl.Amount_Paid__c = pl.Amount__c; // paid without amount_paid in the payload: paid in full
            }
            if (newStatus == 'Paid' && pl.Paid_At__c == null) {
                pl.Paid_At__c = u.paidAtUnix != null ? RazorpayService.fromUnix(u.paidAtUnix) : Datetime.now();
            }
            if (u.eventId != null) {
                pl.Last_Event_Id__c = u.eventId;
            }

            Boolean isChange = oldStatus != pl.Status__c || oldPaid != pl.Amount_Paid__c || u.eventId != null;
            if (!isChange) {
                result.skipped++;
                continue;
            }
            changed.put(pl.Id, pl);
            result.updated++;

            if (newStatus == 'Paid' && !wasPaid) {
                newlyPaid.put(pl.Id, pl);
            } else if (newStatus == 'Partially Paid') {
                partialOpps.add(pl.Opportunity__c);
            }
        }

        if (!changed.isEmpty()) {
            update changed.values();
        }

        Set<Id> paidOpps = new Set<Id>();
        for (Payment_Link__c pl : newlyPaid.values()) {
            paidOpps.add(pl.Opportunity__c);
            tasks.add(
                new Task(
                    Subject = ('Payment received INR ' + pl.Amount_Paid__c.setScale(2).format() + ' via Razorpay').left(255),
                    Description = 'Payment link: ' + pl.Name + ' (' + pl.Razorpay_Link_Id__c + ')\nPayment Id: ' + pl.Razorpay_Payment_Id__c,
                    WhatId = pl.Opportunity__c,
                    OwnerId = pl.Opportunity__r.OwnerId,
                    Status = 'Completed',
                    Priority = 'Normal',
                    ActivityDate = Date.today()
                )
            );
        }
        partialOpps.removeAll(paidOpps);
        updateOpportunities(paidOpps, partialOpps);

        if (!tasks.isEmpty()) {
            insert tasks;
        }
        return result;
    }

    private static void updateOpportunities(Set<Id> paidOpps, Set<Id> partialOpps) {
        Set<Id> all = new Set<Id>(paidOpps);
        all.addAll(partialOpps);
        if (all.isEmpty()) {
            return;
        }
        Map<Id, Decimal> received = new Map<Id, Decimal>();
        for (AggregateResult ar : [
            SELECT Opportunity__c opp, SUM(Amount_Paid__c) total
            FROM Payment_Link__c
            WHERE Opportunity__c IN :all
            GROUP BY Opportunity__c
        ]) {
            received.put((Id) ar.get('opp'), (Decimal) ar.get('total'));
        }
        String wonStage = RazorpayConfig.wonStage();
        Map<Id, Opportunity> current = new Map<Id, Opportunity>([SELECT Id, Payment_Status__c FROM Opportunity WHERE Id IN :all]);

        List<Opportunity> opps = new List<Opportunity>();
        for (Id oppId : all) {
            Opportunity o = new Opportunity(Id = oppId, Amount_Received__c = received.get(oppId));
            if (paidOpps.contains(oppId)) {
                o.Payment_Status__c = 'Paid';
                if (wonStage != null) {
                    o.StageName = wonStage;
                }
            } else if (current.get(oppId)?.Payment_Status__c != 'Paid') {
                o.Payment_Status__c = 'Partially Paid';
            }
            opps.add(o);
        }

        // If a validation rule blocks the stage change, still record the payment.
        List<Database.SaveResult> results = Database.update(opps, false);
        List<Opportunity> retry = new List<Opportunity>();
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'Opportunity update failed for ' + opps[i].Id + ': ' + results[i].getErrors());
                Opportunity o = opps[i];
                retry.add(new Opportunity(Id = o.Id, Amount_Received__c = o.Amount_Received__c, Payment_Status__c = o.Payment_Status__c));
            }
        }
        if (!retry.isEmpty()) {
            Database.update(retry, false);
        }
    }
}
