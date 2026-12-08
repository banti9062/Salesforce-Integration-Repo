/**
 * Razorpay webhook endpoint (public Site):
 *   https://<site-domain>/<site-prefix>/services/apexrest/razorpay/webhook
 *
 * REST -> Platform Event -> handler. This class only:
 *   1. verifies X-Razorpay-Signature = hex(HMAC-SHA256(raw body, webhook secret)), else 401
 *   2. ignores events we do not handle (200)
 *   3. publishes Razorpay_Event__e (all DML happens in RazorpayEventTrigger as Automated Process;
 *      duplicate x-razorpay-event-id values are skipped there, in PaymentLinkUpdater)
 * The Site guest user needs no access to Opportunity or Payment_Link__c.
 */
@RestResource(urlMapping='/razorpay/webhook')
global without sharing class RazorpayWebhookResource {
    @TestVisible
    private static final Set<String> HANDLED_EVENTS = new Set<String>{
        'payment_link.paid',
        'payment_link.partially_paid',
        'payment_link.cancelled',
        'payment_link.expired'
    };

    @HttpPost
    global static void handle() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        Blob body = req.requestBody;

        if (!isValidSignature(body, header(req, 'X-Razorpay-Signature'), RazorpayConfig.webhookSecret())) {
            respond(res, 401, 'invalid_signature');
            return;
        }

        Map<String, Object> payload;
        try {
            payload = (Map<String, Object>) JSON.deserializeUntyped(body.toString());
        } catch (Exception e) {
            respond(res, 400, 'invalid_json');
            return;
        }

        String eventType = (String) payload.get('event');
        if (!HANDLED_EVENTS.contains(eventType)) {
            respond(res, 200, 'ignored');
            return;
        }

        Map<String, Object> linkEntity = entity(payload, 'payment_link');
        if (linkEntity == null || linkEntity.get('id') == null) {
            respond(res, 400, 'missing_payment_link');
            return;
        }
        Map<String, Object> paymentEntity = entity(payload, 'payment');

        // Duplicate event ids are skipped in the trigger (PaymentLinkUpdater), which runs as
        // Automated Process. No query here: the Site guest user has no access to Payment_Link__c.
        String eventId = header(req, 'x-razorpay-event-id');

        PaymentLinkUpdater.LinkUpdate u = PaymentLinkUpdater.fromLinkEntity(linkEntity, paymentEntity);
        Razorpay_Event__e evt = new Razorpay_Event__e(
            Event_Id__c = eventId,
            Event_Type__c = eventType,
            Link_Id__c = u.linkId,
            Reference_Id__c = u.referenceId,
            Link_Status__c = u.razorpayStatus,
            Link_Amount__c = u.linkAmountPaise,
            Amount_Paid__c = u.amountPaidPaise,
            Payment_Id__c = u.paymentId,
            Paid_At_Unix__c = u.paidAtUnix
        );
        Database.SaveResult sr = EventBus.publish(evt);
        if (!sr.isSuccess()) {
            // 5xx makes Razorpay retry later.
            respond(res, 500, 'publish_failed');
            return;
        }
        respond(res, 200, 'accepted');
    }

    @TestVisible
    private static Boolean isValidSignature(Blob body, String signature, String secret) {
        if (body == null || String.isBlank(signature) || String.isBlank(secret)) {
            return false;
        }
        String expected = EncodingUtil.convertToHex(Crypto.generateMac('hmacSHA256', body, Blob.valueOf(secret)));
        return constantTimeEquals(expected, signature.trim().toLowerCase());
    }

    private static Boolean constantTimeEquals(String a, String b) {
        if (a.length() != b.length()) {
            return false;
        }
        Integer diff = 0;
        for (Integer i = 0; i < a.length(); i++) {
            diff |= a.charAt(i) ^ b.charAt(i);
        }
        return diff == 0;
    }

    private static Map<String, Object> entity(Map<String, Object> payload, String key) {
        Object p = payload.get('payload');
        if (!(p instanceof Map<String, Object>)) {
            return null;
        }
        Object wrapper = ((Map<String, Object>) p).get(key);
        if (!(wrapper instanceof Map<String, Object>)) {
            return null;
        }
        Object e = ((Map<String, Object>) wrapper).get('entity');
        return e instanceof Map<String, Object> ? (Map<String, Object>) e : null;
    }

    private static String header(RestRequest req, String name) {
        if (req.headers == null) {
            return null;
        }
        for (String k : req.headers.keySet()) {
            if (k != null && k.equalsIgnoreCase(name)) {
                return req.headers.get(k);
            }
        }
        return null;
    }

    private static void respond(RestResponse res, Integer status, String message) {
        if (res == null) {
            return;
        }
        res.statusCode = status;
        res.addHeader('Content-Type', 'application/json');
        res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{ 'status' => message }));
    }
}
