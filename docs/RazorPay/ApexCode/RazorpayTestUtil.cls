@IsTest
public class RazorpayTestUtil {
    public static final String SECRET = 'test_webhook_secret';

    /** Deterministic config: does not depend on the org's Custom Metadata record. */
    public static void useTestConfig() {
        RazorpayConfig.testOverride = new Razorpay_Config__mdt(
            Webhook_Secret__c = SECRET,
            Won_Stage__c = 'Closed Won',
            Named_Credential__c = 'Razorpay',
            Default_Expiry_Days__c = 7
        );
    }

    public static Opportunity createOpportunity(Decimal amount) {
        Account a = new Account(Name = 'Razorpay Test Account');
        insert a;
        Opportunity o = new Opportunity(Name = 'Razorpay Test Opp', AccountId = a.Id, StageName = 'Prospecting', CloseDate = Date.today().addDays(30), Amount = amount);
        insert o;
        return o;
    }

    public static Payment_Link__c createLink(Id oppId, String linkId, Decimal amount, String status) {
        Payment_Link__c pl = new Payment_Link__c(
            Opportunity__c = oppId,
            Razorpay_Link_Id__c = linkId,
            Reference_Id__c = 'REF-' + linkId,
            Short_URL__c = 'https://rzp.io/i/' + linkId,
            Amount__c = amount,
            Amount_Paid__c = 0,
            Status__c = status
        );
        insert pl;
        return pl;
    }

    public static String linkJson(String linkId, String referenceId, Long amountPaise, Long paidPaise, String status, Boolean withPayments) {
        Map<String, Object> m = new Map<String, Object>{
            'id' => linkId,
            'reference_id' => referenceId,
            'amount' => amountPaise,
            'amount_paid' => paidPaise,
            'status' => status,
            'short_url' => 'https://rzp.io/i/' + linkId,
            'expire_by' => Datetime.now().addDays(7).getTime() / 1000
        };
        if (withPayments) {
            m.put('payments', new List<Object>{
                new Map<String, Object>{ 'payment_id' => 'pay_TEST1', 'amount' => paidPaise, 'created_at' => 1700000000, 'status' => 'captured' }
            });
        }
        return JSON.serialize(m);
    }

    /** Builds a webhook body in Razorpay's format. */
    public static String webhookBody(String event, String linkId, String referenceId, Long amountPaise, Long paidPaise, String status) {
        Map<String, Object> payload = new Map<String, Object>{
            'payment_link' => new Map<String, Object>{
                'entity' => new Map<String, Object>{
                    'id' => linkId,
                    'reference_id' => referenceId,
                    'amount' => amountPaise,
                    'amount_paid' => paidPaise,
                    'status' => status
                }
            }
        };
        if (paidPaise != null && paidPaise > 0) {
            payload.put('payment', new Map<String, Object>{
                'entity' => new Map<String, Object>{ 'id' => 'pay_WEBHOOK1', 'amount' => paidPaise, 'status' => 'captured', 'created_at' => 1700000000 }
            });
        }
        return JSON.serialize(new Map<String, Object>{ 'entity' => 'event', 'event' => event, 'payload' => payload, 'created_at' => 1700000000 });
    }

    public static String sign(String body, String secret) {
        return EncodingUtil.convertToHex(Crypto.generateMac('hmacSHA256', Blob.valueOf(body), Blob.valueOf(secret)));
    }

    /** Simple path-based mock: first matching path fragment wins. */
    public class Mock implements HttpCalloutMock {
        public Map<String, Integer> codes = new Map<String, Integer>();
        public Map<String, String> bodies = new Map<String, String>();
        public List<HttpRequest> requests = new List<HttpRequest>();

        public Mock stub(String pathFragment, Integer code, String body) {
            codes.put(pathFragment, code);
            bodies.put(pathFragment, body);
            return this;
        }

        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            String endpoint = req.getMethod() + ' ' + req.getEndpoint();
            for (String key : codes.keySet()) {
                if (endpoint.contains(key)) {
                    res.setStatusCode(codes.get(key));
                    res.setBody(bodies.get(key));
                    return res;
                }
            }
            res.setStatusCode(404);
            res.setBody('{"error":{"code":"BAD_REQUEST_ERROR","description":"not mocked"}}');
            return res;
        }
    }
}
