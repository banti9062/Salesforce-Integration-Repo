@IsTest
private class RazorpayWebhookResourceTest {
    private static final String LINK = 'plink_WH1';
    private static final String REF = 'REF-plink_WH1';

    private static RestResponse call(String body, String signature, String eventId) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/razorpay/webhook';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(body);
        if (signature != null) {
            req.addHeader('X-Razorpay-Signature', signature);
        }
        if (eventId != null) {
            req.addHeader('x-razorpay-event-id', eventId);
        }
        RestContext.request = req;
        RestContext.response = new RestResponse();
        RazorpayWebhookResource.handle();
        return RestContext.response;
    }

    private static RestResponse callSigned(String body, String eventId) {
        return call(body, RazorpayTestUtil.sign(body, RazorpayTestUtil.SECRET), eventId);
    }

    private static Opportunity setup(String status) {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        RazorpayTestUtil.createLink(opp.Id, LINK, 1500, status);
        return opp;
    }

    private static Payment_Link__c link() {
        return [
            SELECT Status__c, Amount_Paid__c, Razorpay_Payment_Id__c, Paid_At__c, Last_Event_Id__c
            FROM Payment_Link__c
            WHERE Razorpay_Link_Id__c = :LINK
        ];
    }

    @IsTest
    static void paidUpdatesEverything() {
        Opportunity opp = setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');

        Test.startTest();
        RestResponse res = callSigned(body, 'evt_1');
        Test.stopTest(); // delivers Razorpay_Event__e

        Assert.areEqual(200, res.statusCode);
        Payment_Link__c pl = link();
        Assert.areEqual('Paid', pl.Status__c);
        Assert.areEqual(1500, pl.Amount_Paid__c);
        Assert.areEqual('pay_WEBHOOK1', pl.Razorpay_Payment_Id__c);
        Assert.areEqual(Datetime.newInstance(1700000000000L), pl.Paid_At__c);
        Assert.areEqual('evt_1', pl.Last_Event_Id__c);

        Opportunity o = [SELECT Payment_Status__c, Amount_Received__c, StageName, OwnerId FROM Opportunity WHERE Id = :opp.Id];
        Assert.areEqual('Paid', o.Payment_Status__c);
        Assert.areEqual(1500, o.Amount_Received__c);
        Assert.areEqual('Closed Won', o.StageName);

        Task t = [SELECT Subject, Status, OwnerId FROM Task WHERE WhatId = :opp.Id];
        Assert.isTrue(t.Subject.startsWith('Payment received INR'), t.Subject);
        Assert.isTrue(t.Subject.endsWith('via Razorpay'));
        Assert.areEqual('Completed', t.Status);
        Assert.areEqual(o.OwnerId, t.OwnerId);
    }

    @IsTest
    static void invalidSignatureReturns401() {
        Opportunity opp = setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');

        Test.startTest();
        RestResponse bad = call(body, RazorpayTestUtil.sign(body, 'wrong_secret'), 'evt_x');
        RestResponse missing = call(body, null, 'evt_y');
        RestResponse tampered = call(body.replace('150000', '1'), RazorpayTestUtil.sign(body, RazorpayTestUtil.SECRET), 'evt_z');
        Test.stopTest();

        Assert.areEqual(401, bad.statusCode);
        Assert.areEqual(401, missing.statusCode);
        Assert.areEqual(401, tampered.statusCode);
        Assert.areEqual('Created', link().Status__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id]);
    }

    @IsTest
    static void noSecretConfiguredRejectsEverything() {
        setup('Created');
        RazorpayConfig.testOverride = new Razorpay_Config__mdt();
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');
        Assert.areEqual(401, call(body, RazorpayTestUtil.sign(body, 'some_other_key'), 'evt_1').statusCode);
    }

    @IsTest
    static void duplicateEventIgnored() {
        Opportunity opp = setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');

        Test.startTest();
        callSigned(body, 'evt_dup');
        Test.getEventBus().deliver();
        RestResponse second = callSigned(body, 'evt_dup');
        Test.stopTest();

        Assert.areEqual(200, second.statusCode);
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id], 'only one task');
    }

    @IsTest
    static void duplicateInSameBatchIgnoredByHandler() {
        Opportunity opp = setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');
        Test.startTest();
        callSigned(body, 'evt_same');
        callSigned(body, 'evt_same'); // both published before delivery
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id]);
    }

    @IsTest
    static void unknownEventIgnored() {
        setup('Created');
        String body = '{"event":"payment.captured","payload":{}}';
        Test.startTest();
        RestResponse res = callSigned(body, 'evt_u');
        Test.stopTest();
        Assert.areEqual(200, res.statusCode);
        Assert.isTrue(res.responseBody.toString().contains('ignored'));
        Assert.areEqual('Created', link().Status__c);
    }

    @IsTest
    static void badPayloads() {
        setup('Created');
        Assert.areEqual(400, callSigned('not json', 'e1').statusCode);
        Assert.areEqual(400, callSigned('{"event":"payment_link.paid","payload":{}}', 'e2').statusCode);
    }

    @IsTest
    static void partiallyPaid() {
        Opportunity opp = setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.partially_paid', LINK, REF, 150000, 50000, 'partially_paid');
        Test.startTest();
        Assert.areEqual(200, callSigned(body, 'evt_p').statusCode);
        Test.stopTest();

        Payment_Link__c pl = link();
        Assert.areEqual('Partially Paid', pl.Status__c);
        Assert.areEqual(500, pl.Amount_Paid__c);
        Opportunity o = [SELECT Payment_Status__c, Amount_Received__c, StageName FROM Opportunity WHERE Id = :opp.Id];
        Assert.areEqual('Partially Paid', o.Payment_Status__c);
        Assert.areEqual(500, o.Amount_Received__c);
        Assert.areEqual('Prospecting', o.StageName, 'stage unchanged on partial payment');
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id]);
    }

    @IsTest
    static void expiredOnlyUpdatesLink() {
        Opportunity opp = setup('Created');
        update new Opportunity(Id = opp.Id, Payment_Status__c = 'Link Sent');
        String body = RazorpayTestUtil.webhookBody('payment_link.expired', LINK, REF, 150000, 0, 'expired');
        Test.startTest();
        callSigned(body, 'evt_e');
        Test.stopTest();
        Assert.areEqual('Expired', link().Status__c);
        Assert.areEqual('Link Sent', [SELECT Payment_Status__c FROM Opportunity WHERE Id = :opp.Id].Payment_Status__c);
    }

    @IsTest
    static void cancelledOnlyUpdatesLink() {
        setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.cancelled', LINK, REF, 150000, 0, 'cancelled');
        Test.startTest();
        callSigned(body, 'evt_c');
        Test.stopTest();
        Assert.areEqual('Cancelled', link().Status__c);
    }

    @IsTest
    static void paidNeverRegresses() {
        setup('Paid');
        String body = RazorpayTestUtil.webhookBody('payment_link.expired', LINK, REF, 150000, 0, 'expired');
        Test.startTest();
        callSigned(body, 'evt_late');
        Test.stopTest();
        Assert.areEqual('Paid', link().Status__c);
    }

    @IsTest
    static void amountMismatchIsRejected() {
        Opportunity opp = setup('Created');
        // Razorpay says the link was for INR 1.00, we created INR 1500.
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 100, 100, 'paid');
        Test.startTest();
        callSigned(body, 'evt_m');
        Test.stopTest();
        Assert.areEqual('Created', link().Status__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id AND Subject LIKE '%data mismatch%']);
        Assert.areNotEqual('Paid', [SELECT Payment_Status__c FROM Opportunity WHERE Id = :opp.Id].Payment_Status__c);
    }

    @IsTest
    static void unknownLinkIsSkipped() {
        setup('Created');
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', 'plink_UNKNOWN', 'x', 150000, 150000, 'paid');
        Test.startTest();
        Assert.areEqual(200, callSigned(body, 'evt_unk').statusCode);
        Test.stopTest();
        Assert.areEqual('Created', link().Status__c);
    }

    @IsTest
    static void blankWonStageKeepsStage() {
        Opportunity opp = setup('Created');
        RazorpayConfig.testOverride.Won_Stage__c = null;
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');
        Test.startTest();
        callSigned(body, 'evt_ns');
        Test.stopTest();
        Opportunity o = [SELECT Payment_Status__c, StageName FROM Opportunity WHERE Id = :opp.Id];
        Assert.areEqual('Paid', o.Payment_Status__c);
        Assert.areEqual('Prospecting', o.StageName);
    }

    @IsTest
    static void invalidWonStageStillRecordsPayment() {
        Opportunity opp = setup('Created');
        RazorpayConfig.testOverride.Won_Stage__c = 'Not A Real Stage';
        String body = RazorpayTestUtil.webhookBody('payment_link.paid', LINK, REF, 150000, 150000, 'paid');
        Test.startTest();
        callSigned(body, 'evt_bad_stage');
        Test.stopTest();
        Opportunity o = [SELECT Payment_Status__c, Amount_Received__c FROM Opportunity WHERE Id = :opp.Id];
        Assert.areEqual('Paid', o.Payment_Status__c);
        Assert.areEqual(1500, o.Amount_Received__c);
    }
}
