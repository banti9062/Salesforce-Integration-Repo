/**
 * All Razorpay Payment Links API calls go through here, via the "Razorpay" Named Credential
 * (Basic auth from the External Credential: no keys in code).
 *
 *   POST /v1/payment_links              create
 *   POST /v1/payment_links/{id}/cancel  cancel
 *   GET  /v1/payment_links/{id}         fetch (refresh / nightly safety net)
 */
public with sharing class RazorpayService {
    public class RazorpayException extends Exception {
    }

    public static final Set<String> ACTIVE_STATUSES = new Set<String>{ 'Created', 'Partially Paid' };
    public static final Integer MIN_AMOUNT_PAISE = 100; // Razorpay minimum is INR 1
    public static final Integer MAX_EXPIRY_DAYS = 180;

    /** Input from the LWC form. */
    public class LinkRequest {
        public Id opportunityId;
        public Decimal amount;
        public String customerName;
        public String customerEmail;
        public String customerPhone;
        public String description;
        public Integer expiryDays;
        public Boolean notifySms;
        public Boolean notifyEmail;
        public Boolean acceptPartial;
    }

    // ------------------------------------------------------------------ create

    public static Payment_Link__c createPaymentLink(LinkRequest req) {
        if (req == null || req.opportunityId == null) {
            throw new RazorpayException('Opportunity is required.');
        }
        Boolean notifySms = req.notifySms == true;
        Boolean notifyEmail = req.notifyEmail == true;

        if (req.amount == null || req.amount <= 0) {
            throw new RazorpayException('Amount must be greater than zero.');
        }
        Long amountPaise = toPaise(req.amount);
        if (amountPaise < MIN_AMOUNT_PAISE) {
            throw new RazorpayException('Amount must be at least INR 1.00.');
        }
        String phone = normalizePhone(req.customerPhone);
        if (String.isNotBlank(req.customerPhone) && phone == null) {
            throw new RazorpayException(
                'Phone number "' + req.customerPhone + '" is not valid. Use a 10-digit Indian mobile number or +<country code><number>.'
            );
        }
        if (notifySms && phone == null) {
            throw new RazorpayException('A customer phone number is required to notify by SMS.');
        }
        String email = String.isBlank(req.customerEmail) ? null : req.customerEmail.trim();
        if (email != null && !isValidEmail(email)) {
            throw new RazorpayException('Email "' + email + '" is not valid.');
        }
        if (notifyEmail && email == null) {
            throw new RazorpayException('A customer email is required to notify by email.');
        }
        Integer days = req.expiryDays == null ? RazorpayConfig.defaultExpiryDays() : req.expiryDays;
        if (days < 1 || days > MAX_EXPIRY_DAYS) {
            throw new RazorpayException('Expiry must be between 1 and ' + MAX_EXPIRY_DAYS + ' days.');
        }

        Payment_Link__c existing = getActiveLink(req.opportunityId);
        if (existing != null) {
            throw new RazorpayException(
                'An active payment link (' + existing.Name + ') already exists for this opportunity. Cancel it before sending a new one.'
            );
        }

        Opportunity opp = [SELECT Id, Name FROM Opportunity WHERE Id = :req.opportunityId];
        String referenceId = buildReferenceId(opp.Id);
        Datetime expiresAt = Datetime.now().addDays(days);

        Map<String, Object> customer = new Map<String, Object>();
        if (String.isNotBlank(req.customerName)) {
            customer.put('name', req.customerName.trim().left(100));
        }
        if (email != null) {
            customer.put('email', email);
        }
        if (phone != null) {
            customer.put('contact', phone);
        }

        Map<String, Object> body = new Map<String, Object>{
            'amount' => amountPaise,
            'currency' => 'INR',
            'accept_partial' => req.acceptPartial == true,
            'reference_id' => referenceId,
            'description' => String.isBlank(req.description) ? ('Payment for ' + opp.Name).left(2048) : req.description.left(2048),
            'customer' => customer,
            'notify' => new Map<String, Object>{ 'sms' => notifySms, 'email' => notifyEmail },
            'reminder_enable' => true,
            'expire_by' => expiresAt.getTime() / 1000,
            'notes' => new Map<String, Object>{ 'opportunity_id' => String.valueOf(opp.Id) }
        };

        // Callout first, DML after (no uncommitted work before a callout).
        Map<String, Object> res = send('POST', '/v1/payment_links', body);

        Payment_Link__c link = new Payment_Link__c(
            Opportunity__c = opp.Id,
            Razorpay_Link_Id__c = (String) res.get('id'),
            Reference_Id__c = referenceId,
            Short_URL__c = (String) res.get('short_url'),
            Amount__c = fromPaise(amountPaise),
            Amount_Paid__c = 0,
            Status__c = PaymentLinkUpdater.mapStatus((String) res.get('status'), 'Created'),
            Expires_At__c = res.get('expire_by') != null ? fromUnix(toLong(res.get('expire_by'))) : expiresAt,
            Customer_Email__c = email,
            Customer_Phone__c = phone
        );
        insert link;
        update new Opportunity(Id = opp.Id, Payment_Status__c = 'Link Sent');
        return getLink(link.Id);
    }

    // ------------------------------------------------------------------ cancel

    public static Payment_Link__c cancelPaymentLink(Id paymentLinkId) {
        Payment_Link__c link = getLink(paymentLinkId);
        if (!ACTIVE_STATUSES.contains(link.Status__c)) {
            throw new RazorpayException('Only active links can be cancelled. This link is ' + link.Status__c + '.');
        }
        Map<String, Object> res = send('POST', '/v1/payment_links/' + encode(link.Razorpay_Link_Id__c) + '/cancel', null);
        PaymentLinkUpdater.apply(new List<PaymentLinkUpdater.LinkUpdate>{ PaymentLinkUpdater.fromLinkEntity(res, null) });
        return getLink(paymentLinkId);
    }

    // ------------------------------------------------------------------ fetch / refresh

    public static Map<String, Object> fetchPaymentLink(String razorpayLinkId) {
        return send('GET', '/v1/payment_links/' + encode(razorpayLinkId), null);
    }

    public static Payment_Link__c refreshStatus(Id paymentLinkId) {
        Payment_Link__c link = getLink(paymentLinkId);
        if (String.isBlank(link.Razorpay_Link_Id__c)) {
            throw new RazorpayException('This record has no Razorpay Link Id.');
        }
        Map<String, Object> res = fetchPaymentLink(link.Razorpay_Link_Id__c);
        PaymentLinkUpdater.apply(new List<PaymentLinkUpdater.LinkUpdate>{ PaymentLinkUpdater.fromLinkEntity(res, null) });
        return getLink(paymentLinkId);
    }

    // ------------------------------------------------------------------ queries

    public static Payment_Link__c getActiveLink(Id opportunityId) {
        List<Payment_Link__c> links = [
            SELECT Id, Name, Razorpay_Link_Id__c, Reference_Id__c, Short_URL__c, Amount__c, Amount_Paid__c, Status__c,
                Expires_At__c, Paid_At__c, Customer_Email__c, Customer_Phone__c, Razorpay_Payment_Id__c, Opportunity__c
            FROM Payment_Link__c
            WHERE Opportunity__c = :opportunityId AND Status__c IN :ACTIVE_STATUSES
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        return links.isEmpty() ? null : links[0];
    }

    public static Payment_Link__c getLink(Id paymentLinkId) {
        List<Payment_Link__c> links = [
            SELECT Id, Name, Razorpay_Link_Id__c, Reference_Id__c, Short_URL__c, Amount__c, Amount_Paid__c, Status__c,
                Expires_At__c, Paid_At__c, Customer_Email__c, Customer_Phone__c, Razorpay_Payment_Id__c, Opportunity__c
            FROM Payment_Link__c
            WHERE Id = :paymentLinkId
        ];
        if (links.isEmpty()) {
            throw new RazorpayException('Payment link not found or you do not have access to it.');
        }
        return links[0];
    }

    // ------------------------------------------------------------------ HTTP

    @TestVisible
    private static Map<String, Object> send(String method, String path, Map<String, Object> body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + RazorpayConfig.namedCredential() + path);
        req.setMethod(method);
        req.setTimeout(20000);
        req.setHeader('Accept', 'application/json');
        if (body != null) {
            req.setHeader('Content-Type', 'application/json');
            req.setBody(JSON.serialize(body));
        } else if (method == 'POST') {
            req.setHeader('Content-Type', 'application/json');
            req.setBody('{}');
        }

        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (CalloutException e) {
            throw new RazorpayException(
                'Could not reach Razorpay. Check the "Razorpay" Named Credential and that you have the Razorpay Payment Links permission set. (' +
                e.getMessage() + ')'
            );
        }
        Map<String, Object> parsed = parse(res.getBody());
        Integer code = res.getStatusCode();
        if (code < 200 || code >= 300) {
            throw new RazorpayException(errorMessage(code, parsed));
        }
        return parsed;
    }

    @TestVisible
    private static String errorMessage(Integer code, Map<String, Object> parsed) {
        if (code == 401) {
            return 'Razorpay rejected the API keys. Check Key Id / Key Secret on the "Razorpay" External Credential.';
        }
        String description;
        if (parsed != null && parsed.get('error') instanceof Map<String, Object>) {
            description = (String) ((Map<String, Object>) parsed.get('error')).get('description');
        }
        return 'Razorpay error (' + code + '): ' + (String.isBlank(description) ? 'unexpected response' : description);
    }

    private static Map<String, Object> parse(String body) {
        if (String.isBlank(body)) {
            return new Map<String, Object>();
        }
        try {
            Object o = JSON.deserializeUntyped(body);
            return o instanceof Map<String, Object> ? (Map<String, Object>) o : new Map<String, Object>();
        } catch (JSONException e) {
            return new Map<String, Object>();
        }
    }

    // ------------------------------------------------------------------ helpers

    /**
     * Returns an E.164 phone (+<digits>) or null if blank/invalid.
     * 10 digits (optionally 0-prefixed) is treated as an Indian mobile number.
     */
    @TestVisible
    private static String normalizePhone(String raw) {
        if (String.isBlank(raw)) {
            return null;
        }
        String s = raw.trim().replaceAll('[\\s\\-\\(\\)\\.]', '');
        Boolean plus = s.startsWith('+');
        String digits = plus ? s.substring(1) : s;
        if (!digits.isNumeric()) {
            return null;
        }
        if (!plus) {
            if (digits.length() == 11 && digits.startsWith('0')) {
                digits = digits.substring(1);
            }
            if (digits.length() == 10) {
                return '+91' + digits;
            }
            if (digits.length() == 12 && digits.startsWith('91')) {
                return '+' + digits;
            }
            return null;
        }
        return (digits.length() >= 8 && digits.length() <= 15) ? '+' + digits : null;
    }

    private static Boolean isValidEmail(String email) {
        return Pattern.matches('^[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$', email);
    }

    /** Unique, <= 40 chars (Razorpay limit). */
    @TestVisible
    private static String buildReferenceId(Id opportunityId) {
        String rand = String.valueOf(Math.abs(Crypto.getRandomInteger())).leftPad(4, '0').right(4);
        return ('SF-' + String.valueOf(opportunityId).left(15) + '-' + Datetime.now().getTime() + rand).left(40);
    }

    public static Long toPaise(Decimal amount) {
        return amount == null ? null : (amount.setScale(2, RoundingMode.HALF_UP) * 100).longValue();
    }

    public static Decimal fromPaise(Long paise) {
        return paise == null ? null : Decimal.valueOf(paise).divide(100, 2);
    }

    public static Datetime fromUnix(Long seconds) {
        return seconds == null ? null : Datetime.newInstance(seconds * 1000);
    }

    public static Long toLong(Object o) {
        if (o == null) {
            return null;
        }
        if (o instanceof Long) {
            return (Long) o;
        }
        if (o instanceof Integer) {
            Long asLong = (Integer) o;
            return asLong;
        }
        if (o instanceof Decimal) {
            return ((Decimal) o).longValue();
        }
        String s = String.valueOf(o);
        return s.isNumeric() ? Long.valueOf(s) : null;
    }

    private static String encode(String s) {
        return EncodingUtil.urlEncode(s, 'UTF-8');
    }
}
