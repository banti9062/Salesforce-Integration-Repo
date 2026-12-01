@IsTest
private class LinkedInPublisherTest {

    private class LinkedInMock implements HttpCalloutMock {
        Integer postStatus;
        LinkedInMock(Integer postStatus) { this.postStatus = postStatus; }

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            if (req.getEndpoint().endsWith('/v2/userinfo')) {
                res.setStatusCode(200);
                res.setBody('{"sub":"abc123","name":"Test User"}');
            } else {
                res.setStatusCode(postStatus);
                if (postStatus == 201) {
                    res.setHeader('x-restli-id', 'urn:li:share:7000000000000000000');
                } else {
                    res.setBody('{"message":"Something went wrong"}');
                }
            }
            return res;
        }
    }

    private static LinkedIn_Post__c makePost() {
        LinkedIn_Post__c p = new LinkedIn_Post__c(
            Name = 'Test post',
            Post_Content__c = 'Hello (world) #Salesforce',
            Status__c = 'Ready to Post',
            Scheduled_Date__c = System.now().addHours(-1)
        );
        insert p;
        return p;
    }

    @IsTest
    static void publishesDuePost() {
        LinkedIn_Post__c p = makePost();
        Test.setMock(HttpCalloutMock.class, new LinkedInMock(201));

        Test.startTest();
        new LinkedInPostScheduler().execute(null);
        Test.stopTest();

        p = [SELECT Status__c, Posted_Date__c, LinkedIn_Post_URL__c FROM LinkedIn_Post__c WHERE Id = :p.Id];
        System.assertEquals('Posted', p.Status__c);
        System.assertNotEquals(null, p.Posted_Date__c);
        System.assertEquals('https://www.linkedin.com/feed/update/urn:li:share:7000000000000000000/', p.LinkedIn_Post_URL__c);
    }

    @IsTest
    static void marksFailedOnError() {
        LinkedIn_Post__c p = makePost();
        Test.setMock(HttpCalloutMock.class, new LinkedInMock(422));

        Test.startTest();
        new LinkedInPostScheduler().execute(null);
        Test.stopTest();

        p = [SELECT Status__c, Error_Message__c FROM LinkedIn_Post__c WHERE Id = :p.Id];
        System.assertEquals('Failed', p.Status__c);
        System.assert(p.Error_Message__c.contains('422'));
    }

    @IsTest
    static void skipsFuturePost() {
        LinkedIn_Post__c p = makePost();
        p.Scheduled_Date__c = System.now().addDays(1);
        update p;

        Test.startTest();
        new LinkedInPostScheduler().execute(null);
        Test.stopTest();

        System.assertEquals('Ready to Post', [SELECT Status__c FROM LinkedIn_Post__c WHERE Id = :p.Id].Status__c);
    }

    @IsTest
    static void escapesLittleText() {
        String result = LinkedInPublisher.toLittleText('Hi (there) #Salesforce');
        System.assertEquals('Hi \\(there\\) {hashtag|\\#|Salesforce}', result);
    }
}