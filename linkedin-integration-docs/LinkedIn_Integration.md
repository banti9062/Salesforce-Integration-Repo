# Salesforce to LinkedIn Post Integration

Nov 27, 2026 · Org: `<your-org>` (Developer Edition, Org Id `<your-org-id>`, API 68.0)

Everything in this document comes from metadata retrieved from the org, SOQL queries and a test run on 2026-11-27. The retrieved source is in `linkedin-integration-docs/source`.

---

## 1. Overview

We built a way to write LinkedIn posts in Salesforce and publish them to our LinkedIn profile automatically. We write a post as a **LinkedIn Post** record, set its Status to **Ready to Post**, and Apex publishes it through the LinkedIn Posts API. Then the record is updated with the result.

- **Where posts live:** the custom object `LinkedIn_Post__c` (Post Title, Post Content, Hashtags, Status, Scheduled Date, Posted Date, LinkedIn Post URL, Error Message)
- **Who posts:** the LinkedIn member who signed in on the `LinkedIn` Named Credential (named principal `LinkedInPrincipal`)
- **Auth:** Salesforce's built-in **LinkedIn** Auth Provider type (`LinkedInStd`), an External Credential and a Named Credential. No token is stored in Apex.
- **Result on the record:** Status becomes **Posted** with the date and a link to the post, or **Failed** with LinkedIn's error message

### End-to-end flow

```
1. LinkedIn_Post__c record
      We write Post Content and set Status = "Ready to Post"
      (Scheduled Date empty = post now; a future date = wait)
        ↓
2. LinkedInPostScheduler (Schedulable)
      Runs from a scheduled job; finds up to 50 due posts
        ↓
3. LinkedInPublisher (Queueable, Database.AllowsCallouts)
      A schedulable cannot make callouts, so it hands the Ids to a Queueable
        ↓
4. GET callout:LinkedIn/v2/userinfo
      Reads our member id ("sub") → author = urn:li:person:{sub}
        ↓
5. POST callout:LinkedIn/rest/posts
      One callout per post; LinkedIn replies 201 + header x-restli-id
        ↓
6. update posts (one DML, after all callouts)
      Posted  → Posted_Date__c, LinkedIn_Post_URL__c
      Failed  → Error_Message__c
```

---

## 2. Architecture diagram

```mermaid
flowchart TD
    U[User in Salesforce] -->|creates record, Status = Ready to Post| R[(LinkedIn_Post__c)]
    CJ[Scheduled job<br/>CronTrigger 'LinkedIn Post ...'] -->|execute| S[LinkedInPostScheduler<br/>Schedulable]
    S -->|SOQL: Ready to Post and due<br/>LIMIT BATCH_SIZE 50| R
    S -->|System.enqueueJob| Q[LinkedInPublisher<br/>Queueable + AllowsCallouts]
    Q -->|SOQL: re-check Status| R
    Q -->|callout:LinkedIn| NC[Named Credential<br/>LinkedIn<br/>https://api.linkedin.com]
    NC --> EC[External Credential LinkedIn<br/>OAuth, principal LinkedInPrincipal]
    EC --> AP[Auth Provider LinkedInStd<br/>type: LinkedIn]
    AP -.->|OAuth sign-in / token| LIA[linkedin.com/oauth/v2]
    NC -->|GET /v2/userinfo| API[LinkedIn API]
    NC -->|POST /rest/posts| API
    API -->|201 + x-restli-id| Q
    Q -->|update Status, Posted Date,<br/>URL or Error Message| R
    PS[Permission set<br/>LinkedIn_Post_Access] -.->|object/field access +<br/>principal access| R
    PS -.-> EC
```

### Components we built

| Component | Type | Job |
| --- | --- | --- |
| `LinkedIn_Post__c` | Custom object | Stores each post before and after it is published |
| `LinkedIn_Post__c-LinkedIn Post Layout` | Page layout | The record page for writing and checking posts |
| `LinkedIn_Post_Access` | Permission set | Full access to the object and fields + access to the LinkedIn principal |
| `LinkedInStd` | Auth Provider (type **LinkedIn**) | The OAuth sign-in to LinkedIn that we use |
| `LinkedIn` | Auth Provider (type **Open ID Connect**) | Our first try. It still exists but is **not used** (see section 5) |
| `LinkedIn` | External Credential | OAuth using `LinkedInStd`; holds the named principal and its token |
| `LinkedIn` | Named Credential | Base URL `https://api.linkedin.com`; adds the `Authorization` header |
| `LinkedInPostScheduler` | Apex, Schedulable | Finds due posts and enqueues the publisher |
| `LinkedInPublisher` | Apex, Queueable + callouts | Calls LinkedIn and updates the records |
| `LinkedInPublisherTest` | Apex test | 4 tests with an `HttpCalloutMock` |

The org also lists two other Auth Providers with "LinkedIn" in the name, `LinkedInEmiLinkedInAds` and `LinkedInWebDataConnector`. We did not build them, they are not part of this integration, and we did not retrieve them.

---

## 3. Data model

**Object:** `LinkedIn_Post__c` · Label **LinkedIn Post** / **LinkedIn Posts** · Sharing model **Read/Write** · Field history, activities, reports, search, Bulk API and Streaming API enabled.

Object description (from the org): *"The LinkedIn Post object stores LinkedIn posts before and after they are published. It captures Post Title, Post Content, Hashtags, Status (Draft/Ready to Post/Posted/Failed), Posted Date and LinkedIn Post URL. Commonly used for content planning, review before publishing, and automated posting to LinkedIn."*

| Label | API name | Type | Length | Picklist values | Description |
| --- | --- | --- | --- | --- | --- |
| Post Title | `Name` | Text (name field) | Standard (80) | | The record name |
| Post Content | `Post_Content__c` | Long Text Area (15 lines) | 3000 | | Full text of the LinkedIn post, including hashtags. LinkedIn allows up to 3000 characters. |
| Hashtags | `Hashtags__c` | Text | 255 | | Hashtags used in the post, separated by spaces. |
| Status | `Status__c` | Picklist (restricted) | | **Draft** (default), Ready to Post, Posted, Failed | Where the post is in the publishing process. |
| Scheduled Date | `Scheduled_Date__c` | Date/Time | | | When the post should be published. The scheduler posts records with Status = Ready to Post once this time has passed. |
| Posted Date | `Posted_Date__c` | Date/Time | | | When the post was published to LinkedIn. |
| LinkedIn Post URL | `LinkedIn_Post_URL__c` | URL | | | Link to the published post on LinkedIn. |
| Error Message | `Error_Message__c` | Long Text Area (4 lines) | 5000 | | Error returned by LinkedIn when publishing fails. |

**Notes**

- The Apex sends **only `Post_Content__c`** to LinkedIn. `Hashtags__c` is not read by the code, so hashtags must also be typed inside Post Content to appear in the post.
- **Status lifecycle:** `Draft` → (we set) `Ready to Post` → (Apex sets) `Posted` or `Failed`. To retry a failed post, fix it and set Status back to `Ready to Post`.

**Page layout** `LinkedIn Post Layout`
- *Information:* Post Title (required), Status, Hashtags, Post Content, Owner, Scheduled Date, Posted Date, LinkedIn Post URL, Error Message
- *System Information:* Created By, Last Modified By (read only)
- *Related lists:* Activities, History

---

## 4. Security

### Permission set `LinkedIn_Post_Access`

Description: *"Full access to the LinkedIn Post object and its fields."*

**Object access, `LinkedIn_Post__c`**

| Read | Create | Edit | Delete | View All | Modify All |
| --- | --- | --- | --- | --- | --- |
| ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

**Field access** (Read + Edit on all): Error Message, Hashtags, LinkedIn Post URL, Post Content, Posted Date, Scheduled Date, Status.

**External Credential Principal access**

| Principal | Enabled |
| --- | --- |
| `LinkedIn-LinkedInPrincipal` | ✅ |

### Why this matters

- Both Apex classes are `with sharing`, so they run with the record access of the running user.
- A callout through `callout:LinkedIn` only works if the **running user** has access to the `LinkedInPrincipal` principal. For scheduled runs, that is **the user who scheduled the job**. That user must have this permission set.
- The External Credential has a **second named principal, `LinkedInPrinciple`** (sequence 2, note the different spelling). The permission set does **not** give access to it, and nothing in the code uses it. It looks like a leftover from setup.

---

## 5. Authentication setup

The chain is: **Named Credential** `LinkedIn` → **External Credential** `LinkedIn` → **Auth Provider** `LinkedInStd` → LinkedIn OAuth.

> We use Salesforce's built-in LinkedIn Auth Provider type. The Open ID Connect type failed with 'invalid_client Client authentication failed' at the token exchange, and sending client credentials in the header gave 'client_secret is missing'.

### 5.1 Auth Provider `LinkedInStd` (in use)

| Setting | Value |
| --- | --- |
| Provider type | **LinkedIn** (Salesforce built-in) |
| Consumer Key (Client ID) | [stored in Salesforce] |
| Consumer Secret | [stored in Salesforce] |
| Authorize URL | `https://www.linkedin.com/oauth/v2/authorization` |
| Token URL | `https://www.linkedin.com/oauth/v2/accessToken` |
| User Info URL | `https://api.linkedin.com/v2/userinfo` |
| Default scopes | `openid profile w_member_social` |
| PKCE | Off |
| Send access token in header | Off |
| Send client credentials in header | Off |
| Include Org Id in identifier | Off |

Redirect URL to register in the LinkedIn Developer app (standard Salesforce format):
`https://<your-my-domain>.develop.my.salesforce.com/services/authcallback/LinkedInStd`

### 5.2 Auth Provider `LinkedIn` (old, not used)

This is our first try, which still exists in the org. Type **Open ID Connect**, same endpoints and scopes, **PKCE on**, send access token in header on, send client credentials in header off. Consumer Key and Secret: [stored in Salesforce]. The External Credential does not point to it. It is the one that failed with the errors in the note above.

### 5.3 External Credential `LinkedIn`

| Setting | Value |
| --- | --- |
| Authentication protocol | **OAuth 2.0** |
| Auth Provider | `LinkedInStd` |
| Scope parameter | `openid profile w_member_social` |
| Flow | The retrieved metadata has no separate flow-type element. The OAuth sign-in runs through the linked Auth Provider (browser sign-in). |
| Principals | `LinkedInPrincipal`, **Named Principal**, sequence 1 (used) · `LinkedInPrinciple`, **Named Principal**, sequence 2 (not granted) |

"Named Principal" means one shared LinkedIn login for everyone. All posts go to the profile of whoever clicked **Authenticate** on that principal.

**Scopes we need:**
- `openid` + `profile`: to call `/v2/userinfo` and get our member id (`sub`)
- `w_member_social`: to create posts as that member

### 5.4 Named Credential `LinkedIn`

| Setting | Value |
| --- | --- |
| Type | Secured Endpoint |
| URL | `https://api.linkedin.com` |
| External Credential | `LinkedIn` |
| Generate Authorization Header | **On** (Salesforce adds `Authorization: Bearer <token>`) |
| Allow merge fields in header / body | Off / Off |
| Callout status | Enabled |

Because the header is generated, Apex never sees the token. It only uses `callout:LinkedIn/...`.

### 5.5 How we set it up (steps)

1. **LinkedIn Developer app:** we created an app and added the products for *Sign In with LinkedIn using OpenID Connect* and *Share on LinkedIn*, which give the `openid profile w_member_social` scopes. We copied the Client ID and Client Secret.
2. **Auth Provider:** Setup → Auth. Providers → New → type **LinkedIn**, named `LinkedInStd`. We pasted the Client ID and Secret and set the scopes. Our first try with type Open ID Connect (`LinkedIn`) failed; see the note above.
3. **Redirect URL:** we copied the Auth Provider's Callback URL into the LinkedIn app's *Authorized redirect URLs*.
4. **External Credential** `LinkedIn`: protocol OAuth 2.0, Auth Provider `LinkedInStd`, scope `openid profile w_member_social`, named principal `LinkedInPrincipal`.
5. **Named Credential** `LinkedIn`: URL `https://api.linkedin.com`, External Credential `LinkedIn`, Generate Authorization Header on.
6. **Permission set** `LinkedIn_Post_Access`: object and field access plus principal access to `LinkedIn-LinkedInPrincipal`. We assigned it to our user.
7. **Authenticate:** External Credential → Principals → `LinkedInPrincipal` → **Authenticate**, then signed in to LinkedIn and allowed access.
8. **Apex + schedule:** we deployed the three classes and scheduled `LinkedInPostScheduler` (section 7).

---

## 6. Apex classes

Full sources: `force-app/main/default/classes` (LinkedInPublisher, LinkedInPostScheduler, LinkedInPublisherTest).

### 6.1 `LinkedInPostScheduler`

**Purpose:** a Schedulable that picks posts that are due and hands them to `LinkedInPublisher`. It makes no callouts itself.

```apex
public with sharing class LinkedInPostScheduler implements Schedulable
public void execute(SchedulableContext ctx)
```

**Step by step**

```apex
public void execute(SchedulableContext ctx) {
    Datetime now = System.now();
    // 1. Due posts: Ready to Post, and Scheduled Date empty or already passed
    List<LinkedIn_Post__c> due = [
        SELECT Id FROM LinkedIn_Post__c
        WHERE Status__c = 'Ready to Post'
          AND (Scheduled_Date__c = null OR Scheduled_Date__c <= :now)
        ORDER BY Scheduled_Date__c ASC NULLS FIRST       // undated posts first, then oldest
        LIMIT :LinkedInPublisher.BATCH_SIZE              // max 50 per run
    ];
    if (due.isEmpty()) return;                           // 2. nothing to do
    List<Id> ids = new List<Id>();
    for (LinkedIn_Post__c p : due) ids.add(p.Id);
    System.enqueueJob(new LinkedInPublisher(ids));       // 3. callouts happen in the Queueable
}
```

- **Why a Queueable?** Salesforce does not allow callouts directly from a Schedulable's `execute`, so we enqueue a Queueable that has `Database.AllowsCallouts`.
- If more than 50 posts are due, the rest are picked up on the next run.
- The class comment says "Schedule it with the anonymous Apex in `schedule.apex`". That file is **not in this project**. Section 7 gives the anonymous Apex instead.

### 6.2 `LinkedInPublisher`

**Purpose:** the Queueable that calls LinkedIn and writes the result back to each record.

```apex
public with sharing class LinkedInPublisher implements Queueable, Database.AllowsCallouts

public static final String  LINKEDIN_VERSION = '202609';   // LinkedIn-Version header
public static final Integer BATCH_SIZE       = 50;
private static final String NAMED_CREDENTIAL = 'callout:LinkedIn';

public LinkedInPublisher(List<Id> postIds)                 // constructor
public void execute(QueueableContext ctx)                  // main logic
@TestVisible private static String toLittleText(String text)
private static String getAuthorUrn()
private static void publish(LinkedIn_Post__c p, String authorUrn)
private static void markFailed(LinkedIn_Post__c p, String message)
public class LinkedInException extends Exception {}
```

The only public entry points are the **constructor** and **`execute`**. There are **no `postText` or `postRecord` methods** in this class. To post right away, we enqueue the class directly (section 7).

#### Step 1: `execute`, reload and re-check

```apex
List<LinkedIn_Post__c> posts = [
    SELECT Id, Post_Content__c, Status__c FROM LinkedIn_Post__c
    WHERE Id IN :postIds AND Status__c = 'Ready to Post'
];
if (posts.isEmpty()) return;
```
We re-check the Status because a record may have changed between scheduling and running. This stops double-posting.

#### Step 2: `getAuthorUrn`, who is posting

```apex
HttpRequest req = new HttpRequest();
req.setEndpoint('callout:LinkedIn' + '/v2/userinfo');     // → https://api.linkedin.com/v2/userinfo
req.setMethod('GET');
req.setTimeout(20000);
HttpResponse res = new Http().send(req);
if (res.getStatusCode() != 200) throw new LinkedInException('HTTP ' + res.getStatusCode() + ': ' + res.getBody());
Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
return 'urn:li:person:' + (String) body.get('sub');
```
This is one callout per job, not per post. If it fails (for example an expired token), **every** post in the job is marked Failed with *"Could not read your LinkedIn profile: …"* and the job stops.

#### Step 3: `publish`, build and send the post

```apex
Map<String, Object> payload = new Map<String, Object>{
    'author'       => authorUrn,                          // urn:li:person:{sub}
    'commentary'   => toLittleText(p.Post_Content__c),    // escaped text
    'visibility'   => 'PUBLIC',
    'distribution' => new Map<String, Object>{
        'feedDistribution' => 'MAIN_FEED',
        'targetEntities' => new List<Object>(),
        'thirdPartyDistributionChannels' => new List<Object>() },
    'lifecycleState' => 'PUBLISHED',
    'isReshareDisabledByAuthor' => false
};
HttpRequest req = new HttpRequest();
req.setEndpoint('callout:LinkedIn' + '/rest/posts');     // → https://api.linkedin.com/rest/posts
req.setMethod('POST');
req.setTimeout(20000);
req.setHeader('Content-Type', 'application/json');
req.setHeader('LinkedIn-Version', LINKEDIN_VERSION);      // '202609'
req.setHeader('X-Restli-Protocol-Version', '2.0.0');
req.setBody(JSON.serialize(payload));
```

| Callout detail | Value |
| --- | --- |
| Endpoint | `callout:LinkedIn/rest/posts` (LinkedIn Posts API) |
| Method | POST |
| Headers | `Content-Type: application/json`, `LinkedIn-Version: 202609`, `X-Restli-Protocol-Version: 2.0.0`, plus `Authorization` added by the Named Credential |
| Timeout | 20 seconds |
| Success | HTTP **201**. The new post id comes in the response header `x-restli-id` (for example `urn:li:share:…`) |

On success:
```apex
String postUrn = res.getHeader('x-restli-id');
p.Status__c = 'Posted';
p.Posted_Date__c = System.now();
p.Error_Message__c = null;
if (String.isNotBlank(postUrn))
    p.LinkedIn_Post_URL__c = 'https://www.linkedin.com/feed/update/' + postUrn + '/';
```
If Post Content is blank, it throws *"Post Content is empty."* without making a callout.

#### Step 4: `toLittleText`, escape special characters

LinkedIn's `commentary` uses "little text format", where `| { } @ [ ] ( ) < > # \ * _ ~` are reserved. If they are not escaped, the post can get cut short. We put a `\` before each one, then turn `#word` back into a real hashtag:

```apex
String reserved = '\\|{}@[]()<>#*_~';
// ... add '\' before every reserved character ...
return escaped.replaceAll('\\\\#(\\w+)', '{hashtag|\\\\#|$1}');
```
Example from the test: `Hi (there) #Salesforce` → `Hi \(there\) {hashtag|\#|Salesforce}`

#### Step 5: one update at the end

```apex
for (LinkedIn_Post__c p : posts) {
    try { publish(p, authorUrn); }
    catch (Exception e) { markFailed(p, e.getMessage()); }   // Status = Failed, message cut to 5000 chars
}
update posts;   // all callouts are done before this DML
```

#### Error handling summary

| What goes wrong | Result on the record |
| --- | --- |
| `/v2/userinfo` returns non-200 or throws | **All** posts in the job: Failed, *"Could not read your LinkedIn profile: HTTP …"* |
| `/rest/posts` returns anything other than 201 | That post: Failed, *"HTTP {code}: {LinkedIn body}"* |
| Post Content empty | That post: Failed, *"Post Content is empty."* |
| One post fails | Other posts in the same job still go through (try/catch per post) |

#### Governor-limit notes

- **Callouts:** 1 (userinfo) + 1 per post. `BATCH_SIZE = 50` gives at most 51 callouts, well under the limit of 100 per transaction.
- **Callout before DML:** all callouts run before the single `update`, so we never hit *"You have uncommitted work pending"*.
- **Queueable:** the scheduler enqueues one job per run. Each run uses 1 SOQL in the scheduler and 1 SOQL + 1 DML in the publisher.
- **Timeouts:** 20 s per callout. 51 × 20 s is still under the 120 s total callout time only if LinkedIn answers quickly. It is fine in normal use; lower `BATCH_SIZE` if LinkedIn gets slow.

### 6.3 `LinkedInPublisherTest`

**Purpose:** tests with no real callouts. The inner class `LinkedInMock implements HttpCalloutMock` returns `{"sub":"abc123"}` for `/v2/userinfo`, and for `/rest/posts` it returns either 201 with `x-restli-id: urn:li:share:7000000000000000000` or an error status with a JSON body.

| Test | What it checks |
| --- | --- |
| `publishesDuePost` | A past-due Ready to Post record becomes Posted, gets a Posted Date and the correct URL |
| `marksFailedOnError` | A 422 from LinkedIn gives Status Failed and an Error Message containing "422" |
| `skipsFuturePost` | A post scheduled for tomorrow stays Ready to Post |
| `escapesLittleText` | `toLittleText('Hi (there) #Salesforce')` gives `Hi \(there\) {hashtag|\#|Salesforce}` |

---

## 7. Scheduling

### Current scheduled jobs (from the org, 2026-11-27)

`SELECT CronJobDetail.Name, CronExpression, State, NextFireTime FROM CronTrigger WHERE CronJobDetail.Name LIKE 'LinkedIn Post%'`

| Job name | Cron expression | State | Next fire time | Previous fire time |
| --- | --- | --- | --- | --- |
| LinkedIn Post Once 2026-11-26 04:11:45 | `45 11 4 26 11 ? 2026` | DELETED | none | 2026-11-26 12:12:01 UTC |

**There is no active recurring job right now.** The only job is a one-time run that already fired and finished. New "Ready to Post" records will **not** publish until we schedule the job again (below) or post immediately.

### Anonymous Apex (Developer Console → Execute Anonymous, or `sf apex run --file <file>.apex`)

The user who runs these becomes the running user of the job and needs `LinkedIn_Post_Access`.

**Schedule: every hour, on the hour**
```apex
System.schedule('LinkedIn Post Scheduler - Hourly', '0 0 * * * ?', new LinkedInPostScheduler());
```

**Run once, 1 minute from now**
```apex
Datetime t = System.now().addMinutes(1);
String cron = t.second() + ' ' + t.minute() + ' ' + t.hour() + ' '
            + t.day() + ' ' + t.month() + ' ? ' + t.year();
System.schedule('LinkedIn Post Once ' + t.format('yyyy-MM-dd HH:mm:ss'), cron, new LinkedInPostScheduler());
```

**Post immediately**

The class has no `postText` / `postRecord` methods, so we enqueue `LinkedInPublisher` directly.

*Post an existing record (like postRecord):*
```apex
Id postId = 'a0XXXXXXXXXXXXXXX';   // the LinkedIn_Post__c Id
update new LinkedIn_Post__c(Id = postId, Status__c = 'Ready to Post');
System.enqueueJob(new LinkedInPublisher(new List<Id>{ postId }));
```

*Post a piece of text (like postText):*
```apex
LinkedIn_Post__c p = new LinkedIn_Post__c(
    Name = 'Quick post',
    Post_Content__c = 'Hello from Salesforce! #Salesforce',
    Status__c = 'Ready to Post');
insert p;
System.enqueueJob(new LinkedInPublisher(new List<Id>{ p.Id }));
```
Check the record a few seconds later for Status, Posted Date and LinkedIn Post URL.

**Stop all LinkedIn jobs**
```apex
for (CronTrigger ct : [SELECT Id FROM CronTrigger
                       WHERE CronJobDetail.Name LIKE 'LinkedIn Post%'
                       AND State NOT IN ('DELETED', 'COMPLETE')]) {
    System.abortJob(ct.Id);
}
```

---

## 8. Test results

`sf apex run test --class-names LinkedInPublisherTest --code-coverage --result-format human --wait 10` · Test Run Id `707jV00000CiaFV` · 2026-11-27

| Test | Outcome | Time (ms) |
| --- | --- | --- |
| `escapesLittleText` | ✅ Pass | 20 |
| `marksFailedOnError` | ✅ Pass | 131 |
| `publishesDuePost` | ✅ Pass | 54 |
| `skipsFuturePost` | ✅ Pass | 38 |

**4 run, 4 passed, 0 failed (100%)**, total 243 ms.

| Class | Coverage | Lines covered / uncovered |
| --- | --- | --- |
| `LinkedInPostScheduler` | **100%** | 11 / 0 |
| `LinkedInPublisher` | **89%** | 66 / 8 |

Uncovered lines in `LinkedInPublisher` include line 31 (the empty-list return) and lines 37–41 (the userinfo-failure branch). The CLI output cut off the rest of the list. Both classes are above the 75% needed for production. Org-wide coverage was 11%, which comes from other classes in the org.

---

## 9. Current data

**Record count by Status** (2026-11-27)

| Status | Records |
| --- | --- |
| Draft | 2 |
| Posted | 1 |
| Ready to Post | 0 |
| Failed | 0 |
| **Total** | **3** |

**Most recent posts** (only 3 records exist)

| Post Title | Status | Scheduled Date | Posted Date | LinkedIn Post URL |
| --- | --- | --- | --- | --- |
| Telegram voice notes that update Salesforce | Draft | none | none | none |
| How I integrated LinkedIn with Salesforce | Draft | none | none | none |
| Testing Claude with Salesforce via MCP | Posted | none | 2026-11-26 12:12:03 UTC | https://www.linkedin.com/feed/update/urn:li:share:7531691235485315072/ |

The Posted record was published by the one-time job `LinkedIn Post Once 2026-11-26 04:11:45`, which fired at 12:12:01 UTC. That is two seconds before the Posted Date, so the full flow worked end to end in the real org.

---

## 10. Troubleshooting and maintenance

| Error (in `Error_Message__c` or during sign-in) | Cause | Fix |
| --- | --- | --- |
| **HTTP 401** / "Could not read your LinkedIn profile: HTTP 401" | The LinkedIn access token has expired (about every **60 days**) or was revoked | Setup → Named Credentials → External Credentials → `LinkedIn` → Principals → `LinkedInPrincipal` → **Authenticate** again. Then set failed posts back to Ready to Post. |
| **HTTP 403** | A scope is missing. Posting needs `w_member_social`; userinfo needs `openid profile` | Check the products on the LinkedIn app, the scopes on `LinkedInStd` and the External Credential, then re-authenticate |
| **"version not supported"** | LinkedIn has retired the monthly API version in `LINKEDIN_VERSION` (now `202609`). Versions last about a year. | Change `LINKEDIN_VERSION` in `LinkedInPublisher` to a current `YYYYMM`, run the tests and deploy |
| **redirect_uri mismatch** (on Authenticate) | The Salesforce callback URL is not in the LinkedIn app | Add `https://<your-my-domain>.develop.my.salesforce.com/services/authcallback/LinkedInStd` to *Authorized redirect URLs* |
| **invalid_client – Client authentication failed** | Wrong Client ID or Secret, or the Open ID Connect provider type was used | Use the **LinkedIn** type provider `LinkedInStd` and re-enter the Client ID and Secret from the LinkedIn app |
| "client_secret is missing" | "Send client credentials in header" was turned on; LinkedIn wants them in the body | Keep that setting off (it is off on `LinkedInStd`) |
| Callout error about principal or permission | Running or scheduling user lacks principal access | Assign `LinkedIn_Post_Access` to that user |
| "Post Content is empty." | The record has no Post Content | Fill it in and set Ready to Post |
| Post stuck on Ready to Post | No active scheduled job (true right now), or Scheduled Date is in the future | Schedule the job (section 7) or post immediately |

---

## 11. Current API status

**Checked:** 2026-11-27, 05:54 (org time) · **Overall: ✅ Working**

### What we checked

We ran a read-only call through the Named Credential to LinkedIn's `/v2/userinfo` endpoint. This is the same call `LinkedInPublisher` makes first in every job. It does not create a post or change any record.

| Check | Result | What it proves |
| --- | --- | --- |
| `GET callout:LinkedIn/v2/userinfo` | ✅ HTTP **200** | Named Credential → External Credential → Auth Provider chain works |
| OAuth access token | ✅ Valid | The `LinkedInPrincipal` login has not expired or been revoked |
| Member returned | ✅ Banti Shrivastav, `sub` present | Apex can build the author URN `urn:li:person:{sub}` |
| Permission / principal access | ✅ OK | The running user has `LinkedIn_Post_Access` |
| Last real post (`POST /rest/posts`) | ✅ 2026-11-26 12:12:03 UTC | Posting worked end to end one day earlier |
| Active scheduled job | ❌ **None** | Ready to Post records will **not** publish automatically |

We did not call `POST /rest/posts` during this check, because that would publish a real post on LinkedIn.

### Status in short

- **API and authentication:** working.
- **Automatic posting:** stopped, because no job is scheduled. Schedule `LinkedInPostScheduler` (section 7) to turn it back on.
- **Next risk:** the token expires about 60 days after the last Authenticate. Watch for HTTP 401 in `Error_Message__c`.

### How to run this check again

The script is saved at `linkedin-integration-docs/scripts/check_linkedin_api.apex`:

```apex
HttpRequest req = new HttpRequest();
req.setEndpoint('callout:LinkedIn/v2/userinfo');
req.setMethod('GET');
req.setTimeout(20000);
HttpResponse res = new Http().send(req);
System.debug('LI_STATUS=' + res.getStatusCode());
if (res.getStatusCode() == 200) {
    Map<String, Object> b = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    System.debug('LI_NAME=' + b.get('name') + ' | HAS_SUB=' + (b.get('sub') != null));
} else {
    System.debug('LI_BODY=' + res.getBody().left(500));
}
```

Run it from the project folder:

```
sf apex run --file linkedin-integration-docs/scripts/check_linkedin_api.apex
```

| You see | Meaning | Action |
| --- | --- | --- |
| `LI_STATUS=200` | Working | None |
| `LI_STATUS=401` | Token expired or revoked | Re-authenticate `LinkedInPrincipal` (section 10) |
| `LI_STATUS=403` | Missing scope | Check `openid profile w_member_social` (section 10) |
| Exception about principal / permission | User lacks access | Assign `LinkedIn_Post_Access` |

### Maintenance checklist

- [ ] Re-authenticate `LinkedInPrincipal` before the ~60-day token expiry
- [ ] Check `LINKEDIN_VERSION` about every 6–12 months
- [ ] Schedule a recurring job (there is none active now)
- [ ] Optional cleanup: delete the unused Open ID Connect Auth Provider `LinkedIn` and the unused principal `LinkedInPrinciple`
- [ ] Optional: make the code use `Hashtags__c`, or remove the field, since the Apex ignores it today
- [ ] Optional: add a test for the userinfo-failure branch to cover the last 8 lines
- [ ] Never commit Client Secrets. The Auth Provider files in `force-app/main/default/authproviders` have `consumerSecret` set to `REPLACE_WITH_LINKEDIN_CLIENT_SECRET`; enter the real secret in Setup only.
