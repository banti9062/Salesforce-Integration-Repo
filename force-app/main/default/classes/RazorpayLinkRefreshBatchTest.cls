@IsTest
private class RazorpayLinkRefreshBatchTest {
    @IsTest
    static void batchRefreshesActiveLinks() {
        RazorpayTestUtil.useTestConfig();
        Opportunity opp = RazorpayTestUtil.createOpportunity(1500);
        RazorpayTestUtil.createLink(opp.Id, 'plink_B1', 1000, 'Created');
        RazorpayTestUtil.createLink(opp.Id, 'plink_B2', 500, 'Created');
        RazorpayTestUtil.createLink(opp.Id, 'plink_B3', 500, 'Created');
        RazorpayTestUtil.createLink(opp.Id, 'plink_DONE', 200, 'Cancelled');

        RazorpayTestUtil.Mock mock = new RazorpayTestUtil.Mock()
            .stub('plink_B1', 200, RazorpayTestUtil.linkJson('plink_B1', 'REF-plink_B1', 100000, 100000, 'paid', true))
            .stub('plink_B2', 200, RazorpayTestUtil.linkJson('plink_B2', 'REF-plink_B2', 50000, 0, 'expired', false))
            .stub('plink_B3', 500, '{"error":{"description":"server error"}}');
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Database.executeBatch(new RazorpayLinkRefreshBatch(), RazorpayLinkRefreshBatch.SCOPE);
        Test.stopTest();

        List<String> called = new List<String>();
        for (HttpRequest r : mock.requests) {
            if (r.getEndpoint().startsWith('callout:Razorpay/')) {
                called.add(r.getEndpoint()); // ignore callouts from other org automation (e.g. Account triggers)
            }
        }
        Assert.areEqual(3, called.size(), 'only active links are fetched: ' + called);
        Map<String, String> statuses = new Map<String, String>();
        for (Payment_Link__c pl : [SELECT Razorpay_Link_Id__c, Status__c FROM Payment_Link__c]) {
            statuses.put(pl.Razorpay_Link_Id__c, pl.Status__c);
        }
        Assert.areEqual('Paid', statuses.get('plink_B1'));
        Assert.areEqual('Expired', statuses.get('plink_B2'));
        Assert.areEqual('Created', statuses.get('plink_B3'), 'failed fetch leaves the link alone');
        Assert.areEqual('Cancelled', statuses.get('plink_DONE'));
        Assert.areEqual('Paid', [SELECT Payment_Status__c FROM Opportunity WHERE Id = :opp.Id].Payment_Status__c);
    }

    @IsTest
    static void scheduleNightly() {
        Test.startTest();
        Id jobId = RazorpayLinkRefreshBatch.scheduleNightly();
        Test.stopTest();
        CronTrigger ct = [SELECT CronExpression FROM CronTrigger WHERE Id = :jobId];
        Assert.areEqual(RazorpayLinkRefreshBatch.CRON, ct.CronExpression);
    }

    @IsTest
    static void schedulableStartsBatch() {
        Test.setMock(HttpCalloutMock.class, new RazorpayTestUtil.Mock());
        Test.startTest();
        new RazorpayLinkRefreshBatch().execute((SchedulableContext) null);
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'BatchApex' AND ApexClass.Name = 'RazorpayLinkRefreshBatch']);
    }
}
