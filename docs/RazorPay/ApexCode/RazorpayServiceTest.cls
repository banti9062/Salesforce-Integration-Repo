@IsTest
private class RazorpayServiceTest {
    private static RazorpayService.LinkRequest request(Id oppId) {
        RazorpayService.LinkRequest r = new RazorpayService.LinkRequest();
        r.opportunityId = oppId;
        r.amount = 1500;
        r.customerName = 'Asha Rao';
        r.customerEmail = 'asha@example.com';
        r.customerPhone = '98765 43210';
        r.description = 'Test';
        r.expiryDays = 7;
        r.notifySms = true;
        r.notifyEmail = true;
        return r;
    }

    private static String expectError(RazorpayService.LinkRequest r) {
        try {
            RazorpayService.createPaymentLink(r);
        } catch (RazorpayService.RazorpayException e) {
            return e.getMessage();
        }
        return null;
    }

    @IsTest
    static void createLinkSuccess() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        RazorpayTestUtil.Mock mock = new RazorpayTestUtil.Mock()
            .stub('POST callout:Razorpay/v1/payment_links', 200, RazorpayTestUtil.linkJson('plink_NEW1', 'ref', 150000, 0, 'created', false));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Payment_Link__c pl = RazorpayService.createPaymentLink(request(opp.Id));
        Test.stopTest();

        Assert.areEqual('plink_NEW1', pl.Razorpay_Link_Id__c);
        Assert.areEqual('Created', pl.Status__c);
        Assert.areEqual(1500, pl.Amount__c);
        Assert.areEqual('+919876543210', pl.Customer_Phone__c);
        Assert.areEqual('Link Sent', [SELECT Payment_Status__c FROM Opportunity WHERE Id = :opp.Id].Payment_Status__c);

        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(mock.requests[0].getBody());
        Assert.areEqual(150000, sent.get('amount'), 'amount must be sent in paise');
        Assert.areEqual('INR', sent.get('currency'));
        Assert.areEqual(true, sent.get('reminder_enable'));
        Assert.areEqual(pl.Reference_Id__c, sent.get('reference_id'));
        Assert.areEqual(String.valueOf(opp.Id), ((Map<String, Object>) sent.get('notes')).get('opportunity_id'));
        Assert.isTrue(((String) sent.get('reference_id')).length() <= 40);
    }

    @IsTest
    static void controllerFlow() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(999);
        Contact c = new Contact(LastName = 'Rao', FirstName = 'Asha', Email = 'asha@example.com', MobilePhone = '9876543210');
        insert c;
        insert new OpportunityContactRole(OpportunityId = opp.Id, ContactId = c.Id, IsPrimary = true, Role = 'Decision Maker');

        PaymentLinkController.InitData d = PaymentLinkController.getInitData(opp.Id);
        Assert.areEqual(999, d.amount);
        Assert.areEqual('asha@example.com', d.customerEmail);
        Assert.areEqual('9876543210', d.customerPhone);
        Assert.areEqual(7, d.defaultExpiryDays);
        Assert.isNull(d.activeLink);

        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock().stub('POST callout:Razorpay/v1/payment_links', 200, RazorpayTestUtil.linkJson('plink_C1', 'r', 99900, 0, 'created', false))
        );
        Test.startTest();
        Payment_Link__c pl = PaymentLinkController.createLink(JSON.serialize(request(opp.Id)));
        Test.stopTest();
        Assert.areEqual('plink_C1', pl.Razorpay_Link_Id__c);
        Assert.areEqual(pl.Id, PaymentLinkController.getInitData(opp.Id).activeLink.Id);
    }

    @IsTest
    static void blocksSecondActiveLink() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        RazorpayTestUtil.createLink(opp.Id, 'plink_ACTIVE', 1500, 'Created');
        RazorpayTestUtil.Mock mock = new RazorpayTestUtil.Mock();
        Test.setMock(HttpCalloutMock.class, mock);

        String err = expectError(request(opp.Id));
        Assert.isTrue(err.contains('already exists'), err);
        Assert.areEqual(0, mock.requests.size(), 'no callout when blocked');

        // Controller wraps it as an AuraHandledException with the same friendly message.
        try {
            PaymentLinkController.createLink(JSON.serialize(request(opp.Id)));
            Assert.fail('expected exception');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('already exists'));
        }
    }

    @IsTest
    static void allowsNewLinkAfterPaid() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        RazorpayTestUtil.createLink(opp.Id, 'plink_OLD', 1500, 'Paid');
        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock().stub('POST callout:Razorpay/v1/payment_links', 200, RazorpayTestUtil.linkJson('plink_NEW2', 'r', 150000, 0, 'created', false))
        );
        Test.startTest();
        Payment_Link__c pl = RazorpayService.createPaymentLink(request(opp.Id));
        Test.stopTest();
        Assert.areEqual('plink_NEW2', pl.Razorpay_Link_Id__c);
    }

    @IsTest
    static void validationErrors() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Test.setMock(HttpCalloutMock.class, new RazorpayTestUtil.Mock());

        RazorpayService.LinkRequest r = request(opp.Id);
        r.amount = 0;
        Assert.isTrue(expectError(r).contains('greater than zero'));

        r = request(opp.Id);
        r.amount = 0.5;
        Assert.isTrue(expectError(r).contains('at least INR 1'));

        r = request(opp.Id);
        r.customerPhone = '12345';
        Assert.isTrue(expectError(r).contains('not valid'));

        r = request(opp.Id);
        r.customerPhone = null;
        Assert.isTrue(expectError(r).contains('required to notify by SMS'));

        r = request(opp.Id);
        r.customerEmail = 'not-an-email';
        Assert.isTrue(expectError(r).contains('not valid'));

        r = request(opp.Id);
        r.customerEmail = null;
        Assert.isTrue(expectError(r).contains('required to notify by email'));

        r = request(opp.Id);
        r.expiryDays = 0;
        Assert.isTrue(expectError(r).contains('Expiry'));

        r = request(null);
        Assert.isTrue(expectError(r).contains('Opportunity is required'));
    }

    @IsTest
    static void razorpayErrorIsShown() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock()
                .stub('POST callout:Razorpay/v1/payment_links', 400, '{"error":{"code":"BAD_REQUEST_ERROR","description":"The contact number is invalid"}}')
        );
        Test.startTest();
        String err = expectError(request(opp.Id));
        Test.stopTest();
        Assert.areEqual('Razorpay error (400): The contact number is invalid', err);
        Assert.areEqual(0, [SELECT COUNT() FROM Payment_Link__c]);
    }

    @IsTest
    static void authErrorIsFriendly() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock().stub('POST callout:Razorpay/v1/payment_links', 401, '{"error":{"description":"Authentication failed"}}')
        );
        Test.startTest();
        String err = expectError(request(opp.Id));
        Test.stopTest();
        Assert.isTrue(err.contains('API keys'), err);
        Assert.isTrue(RazorpayService.errorMessage(500, null).contains('unexpected response'));
    }

    @IsTest
    static void cancelLink() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Payment_Link__c pl = RazorpayTestUtil.createLink(opp.Id, 'plink_CAN', 1500, 'Created');
        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock().stub('/cancel', 200, RazorpayTestUtil.linkJson('plink_CAN', 'REF-plink_CAN', 150000, 0, 'cancelled', false))
        );
        Test.startTest();
        Payment_Link__c res = PaymentLinkController.cancelLink(pl.Id);
        Test.stopTest();
        Assert.areEqual('Cancelled', res.Status__c);

        // Cancelling again is refused.
        try {
            RazorpayService.cancelPaymentLink(pl.Id);
            Assert.fail('expected exception');
        } catch (RazorpayService.RazorpayException e) {
            Assert.isTrue(e.getMessage().contains('Only active links'));
        }
    }

    @IsTest
    static void cancelErrorFromRazorpay() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Payment_Link__c pl = RazorpayTestUtil.createLink(opp.Id, 'plink_CANERR', 1500, 'Created');
        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock().stub('/cancel', 400, '{"error":{"description":"Payment link cannot be cancelled"}}')
        );
        Test.startTest();
        try {
            PaymentLinkController.cancelLink(pl.Id);
            Assert.fail('expected exception');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('cannot be cancelled'));
        }
        Test.stopTest();
        Assert.areEqual('Created', [SELECT Status__c FROM Payment_Link__c WHERE Id = :pl.Id].Status__c);
    }

    @IsTest
    static void refreshMarksPaid() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Payment_Link__c pl = RazorpayTestUtil.createLink(opp.Id, 'plink_REF', 1500, 'Created');
        Test.setMock(
            HttpCalloutMock.class,
            new RazorpayTestUtil.Mock().stub('GET callout:Razorpay/v1/payment_links/plink_REF', 200, RazorpayTestUtil.linkJson('plink_REF', 'REF-plink_REF', 150000, 150000, 'paid', true))
        );
        Test.startTest();
        Payment_Link__c res = PaymentLinkController.refreshLink(pl.Id);
        Test.stopTest();

        Assert.areEqual('Paid', res.Status__c);
        Assert.areEqual(1500, res.Amount_Paid__c);
        Assert.areEqual('pay_TEST1', res.Razorpay_Payment_Id__c);
        Assert.isNotNull(res.Paid_At__c);
        Opportunity o = [SELECT Payment_Status__c, Amount_Received__c, StageName FROM Opportunity WHERE Id = :opp.Id];
        Assert.areEqual('Paid', o.Payment_Status__c);
        Assert.areEqual(1500, o.Amount_Received__c);
        Assert.areEqual('Closed Won', o.StageName);
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id AND Subject LIKE 'Payment received INR%' AND Status = 'Completed']);
    }

    @IsTest
    static void refreshErrors() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        Payment_Link__c pl = RazorpayTestUtil.createLink(opp.Id, 'plink_404', 1500, 'Created');
        Test.setMock(HttpCalloutMock.class, new RazorpayTestUtil.Mock());
        Test.startTest();
        try {
            PaymentLinkController.refreshLink(pl.Id);
            Assert.fail('expected exception');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('404'));
        }
        Test.stopTest();
        try {
            PaymentLinkController.getInitData(null);
            Assert.fail('expected exception');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e.getMessage());
        }
    }

    @IsTest
    static void helpers() {
        Assert.areEqual('+919876543210', RazorpayService.normalizePhone('09876543210'));
        Assert.areEqual('+919876543210', RazorpayService.normalizePhone('919876543210'));
        Assert.areEqual('+919876543210', RazorpayService.normalizePhone('+91 98765-43210'));
        Assert.areEqual('+14155550100', RazorpayService.normalizePhone('+1 (415) 555-0100'));
        Assert.isNull(RazorpayService.normalizePhone('abc'));
        Assert.isNull(RazorpayService.normalizePhone('+12'));
        Assert.isNull(RazorpayService.normalizePhone(''));
        Assert.areEqual(12345L, RazorpayService.toPaise(123.45));
        Assert.areEqual(123.45, RazorpayService.fromPaise(12345L));
        Assert.areEqual(5L, RazorpayService.toLong('5'));
        Assert.areEqual(5L, RazorpayService.toLong(5));
        Assert.areEqual(5L, RazorpayService.toLong(5.0));
        Assert.isNull(RazorpayService.toLong(null));
        Assert.isNull(RazorpayService.toLong('x'));
        Assert.areEqual('Partially Paid', PaymentLinkUpdater.mapStatus('partially_paid', null));
        Assert.areEqual('X', PaymentLinkUpdater.mapStatus('weird', 'X'));

        // Real config path (whatever the org has): must not throw.
        RazorpayConfig.testOverride = null;
        Assert.isNotNull(RazorpayConfig.namedCredential());
        Assert.isTrue(RazorpayConfig.defaultExpiryDays() >= 1);
        RazorpayConfig.wonStage();
        RazorpayConfig.webhookSecret();
    }
}
