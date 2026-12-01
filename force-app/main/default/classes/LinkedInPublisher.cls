/**
 * Publishes LinkedIn_Post__c records to the LinkedIn profile of the member
 * who authenticated the "LinkedIn" Named Credential.
 *
 * Runs as a Queueable because Schedulable classes cannot make callouts directly.
 * LinkedIn Posts API: POST https://api.linkedin.com/rest/posts (needs w_member_social).
 */
public with sharing class LinkedInPublisher implements Queueable, Database.AllowsCallouts {

    // Monthly API version (YYYYMM). LinkedIn retires old versions after about a year,
    // so bump this when you see a "version not supported" error.
    public static final String LINKEDIN_VERSION = '202609';
    private static final String NAMED_CREDENTIAL = 'callout:LinkedIn';

    // Each record uses 1 callout (+1 for userinfo per job); stay well under the 100-callout limit.
    public static final Integer BATCH_SIZE = 50;

    private List<Id> postIds;

    public LinkedInPublisher(List<Id> postIds) {
        this.postIds = postIds;
    }

    public void execute(QueueableContext ctx) {
        List<LinkedIn_Post__c> posts = [
            SELECT Id, Post_Content__c, Status__c
            FROM LinkedIn_Post__c
            WHERE Id IN :postIds AND Status__c = 'Ready to Post'
        ];
        if (posts.isEmpty()) {
            return;
        }

        String authorUrn;
        try {
            authorUrn = getAuthorUrn();
        } catch (Exception e) {
            for (LinkedIn_Post__c p : posts) {
                markFailed(p, 'Could not read your LinkedIn profile: ' + e.getMessage());
            }
            update posts;
            return;
        }

        for (LinkedIn_Post__c p : posts) {
            try {
                publish(p, authorUrn);
            } catch (Exception e) {
                markFailed(p, e.getMessage());
            }
        }
        // All callouts are done before this DML, so there is no "uncommitted work" error.
        update posts;
    }

    /** Gets urn:li:person:{id} for the authenticated member (needs the openid + profile scopes). */
    private static String getAuthorUrn() {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + '/v2/userinfo');
        req.setMethod('GET');
        req.setTimeout(20000);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new LinkedInException('HTTP ' + res.getStatusCode() + ': ' + res.getBody());
        }
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        return 'urn:li:person:' + (String) body.get('sub');
    }

    private static void publish(LinkedIn_Post__c p, String authorUrn) {
        if (String.isBlank(p.Post_Content__c)) {
            throw new LinkedInException('Post Content is empty.');
        }

        Map<String, Object> distribution = new Map<String, Object>{
            'feedDistribution' => 'MAIN_FEED',
            'targetEntities' => new List<Object>(),
            'thirdPartyDistributionChannels' => new List<Object>()
        };
        Map<String, Object> payload = new Map<String, Object>{
            'author' => authorUrn,
            'commentary' => toLittleText(p.Post_Content__c),
            'visibility' => 'PUBLIC',
            'distribution' => distribution,
            'lifecycleState' => 'PUBLISHED',
            'isReshareDisabledByAuthor' => false
        };

        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + '/rest/posts');
        req.setMethod('POST');
        req.setTimeout(20000);
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('LinkedIn-Version', LINKEDIN_VERSION);
        req.setHeader('X-Restli-Protocol-Version', '2.0.0');
        req.setBody(JSON.serialize(payload));

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 201) {
            throw new LinkedInException('HTTP ' + res.getStatusCode() + ': ' + res.getBody());
        }

        String postUrn = res.getHeader('x-restli-id');
        p.Status__c = 'Posted';
        p.Posted_Date__c = System.now();
        p.Error_Message__c = null;
        if (String.isNotBlank(postUrn)) {
            p.LinkedIn_Post_URL__c = 'https://www.linkedin.com/feed/update/' + postUrn + '/';
        }
    }

    private static void markFailed(LinkedIn_Post__c p, String message) {
        p.Status__c = 'Failed';
        p.Error_Message__c = message == null ? null : message.left(5000);
    }

    /**
     * LinkedIn's "little text format" treats | { } @ [ ] ( ) < > # \ * _ ~ as reserved.
     * Unescaped, they can cut the post short. Escape them all, then turn #word into a
     * real hashtag using LinkedIn's {hashtag|\#|word} template.
     */
    @TestVisible
    private static String toLittleText(String text) {
        String reserved = '\\|{}@[]()<>#*_~';
        List<String> out = new List<String>();
        for (Integer i = 0; i < text.length(); i++) {
            String c = text.substring(i, i + 1);
            out.add(reserved.contains(c) ? '\\' + c : c);
        }
        String escaped = String.join(out, '');
        // At this point "#Salesforce" has become "\#Salesforce".
        return escaped.replaceAll('\\\\#(\\w+)', '{hashtag|\\\\#|$1}');
    }

    public class LinkedInException extends Exception {}
}