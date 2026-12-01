# Salesforce Integrations: Telegram Voice Bot + LinkedIn Publisher

Two Salesforce integrations in one SFDX project (`force-app/main/default`):

| Integration | What it does | Main components |
|---|---|---|
| **Telegram Voice Bot** | Voice/text messages in Telegram create, read, update or delete Salesforce records | `TelegramWebhookResource`, `TelegramClient`, `TelegramReplyJob`, `VoiceCommandJob`, `VoiceCommandExecutor`, `GroqClient`, `VoiceBotConfig`, `VoiceBotTestResource`, `VoiceCommandTrigger`, `Voice_Command__e`, `Voice_Command_Log__c`, `Voice_Bot_Config__mdt`, `VoiceBot` Site, `VoiceBotHome` page, `Voice_Bot_Admin` permission set, Remote Sites `Telegram_API` / `Groq_API` |
| **LinkedIn Publisher** | Publishes `LinkedIn_Post__c` records to LinkedIn (immediately or on a schedule) | `LinkedInPublisher`, `LinkedInPostScheduler`, `LinkedInPublisherTest`, `LinkedIn_Post__c` (+ layout), Auth Providers `LinkedIn` / `LinkedInStd`, External Credential + Named Credential `LinkedIn`, `LinkedIn_Post_Access` permission set |

`manifest/telegram-linkedin-package.xml` lists every component, for retrieve/deploy:
```bash
sf project retrieve start -x manifest/telegram-linkedin-package.xml -o <your-org>
sf project deploy start   -x manifest/telegram-linkedin-package.xml -o <your-org>
```

> **Placeholders: replace before deploying.** No secrets are stored in this repo.
> - `sites/VoiceBot.site-meta.xml`: `REPLACE_WITH_YOUR_ADMIN_USERNAME` → your org's admin username.
> - `authproviders/LinkedIn*.authprovider-meta.xml`: `REPLACE_WITH_LINKEDIN_CLIENT_ID` / `REPLACE_WITH_LINKEDIN_CLIENT_SECRET` → your LinkedIn app's credentials (better: set the secret in Setup after deploying, and never commit it).
> - Telegram token, Groq key and webhook secret go in the `Voice_Bot_Config__mdt` record `Default` in your org (Step 4), never in source.

Full guides: [`docs/Telegram Voice Bot for Salesforce.md`](docs/Telegram%20Voice%20Bot%20for%20Salesforce.md) and [`linkedin-integration-docs/LinkedIn_Integration.md`](linkedin-integration-docs/LinkedIn_Integration.md).

---

# Telegram Voice Bot for Salesforce

Send a voice note (or text) to your Telegram bot and it will **create, read, update or delete** Salesforce records.
Free stack: Telegram Bot API + Groq free tier (Whisper + Llama) + Salesforce Developer org / sandbox.

```
Telegram voice note
  → Salesforce Site (TelegramWebhookResource, guest user, returns 200 fast)
  → Platform Event Voice_Command__e
  → VoiceCommandTrigger → VoiceCommandJob (Queueable, callouts)
       1. download audio from Telegram
       2. Groq Whisper  → text
       3. Groq LLM      → JSON command
       4. VoiceCommandExecutor → whitelist check → DML / SOQL
  → TelegramReplyJob → reply in Telegram
  → every request saved in Voice Command Log
```

Update and delete are never run directly. The bot shows what will change and waits for **YES** (valid 10 minutes).

---

## Step 1: Create the Telegram bot
1. In Telegram, open **@BotFather** → `/newbot` → choose a name → copy the **bot token**.
2. Open your new bot and send it `/start`.
3. In the browser open: `https://api.telegram.org/bot<TOKEN>/getUpdates`
   Find `"chat":{"id": 123456789 ...}` → this is your **chat id**.
   (Do this before Step 6. After the webhook is set, getUpdates stops working.)

## Step 2: Get a Groq API key
Sign up at https://console.groq.com → API Keys → Create key.

## Step 3: Deploy to your org
```bash
sf org login web --alias voicebot          # use --instance-url https://test.salesforce.com for a sandbox
sf project deploy start --source-dir force-app --target-org voicebot
sf org assign permset --name Voice_Bot_Admin --target-org voicebot
```
This deploys: Apex classes, trigger, Platform Event, the log object and tab, the Custom Metadata Type, Remote Site Settings for `api.telegram.org` and `api.groq.com`, and a permission set.

## Step 4: Add the config record
Setup → **Custom Metadata Types** → Voice Bot Config → **Manage Records** → New

| Field | Value |
|---|---|
| Label / Name | `Default` (must be exactly this) |
| Telegram Bot Token | token from Step 1 |
| Groq API Key | key from Step 2 |
| Webhook Secret | any random string, letters/numbers/`_`/`-` only, e.g. `vb_9f3kQ27xLm` |
| Allowed Chat Ids | your chat id (comma-separate if more than one) |
| Default Owner Id | your User Id (005...) so new records are owned by you |
| Groq Chat Model | leave blank for `openai/gpt-oss-120b`, or enter any current Groq chat model |

## Step 5: Create the public Site
1. Setup → **Sites** → register a Site domain if asked.
2. **New** → Label `VoiceBot`, Path `voicebot`, Active ✔, Default page: any (e.g. `InMaintenance`) → Save.
3. On the site → **Public Access Settings** → **Enabled Apex Class Access** → add `TelegramWebhookResource`.
4. Your webhook URL is:
   `https://<your-site-domain>/voicebot/services/apexrest/telegram/webhook`
   (Site domain looks like `xxxx-dev-ed.develop.my.salesforce-sites.com` for a dev org.)

## Step 6: Connect Telegram to Salesforce
Open in the browser (one line):
```
https://api.telegram.org/bot<TOKEN>/setWebhook?url=<WEBHOOK_URL>&secret_token=<WEBHOOK_SECRET>&allowed_updates=["message"]
```
Check it: `https://api.telegram.org/bot<TOKEN>/getWebhookInfo`. `last_error_message` should be empty.

## Step 7: Test
Start with **text**, then voice:
1. `/help`
2. "show latest leads"
3. Voice: "Create a lead Ramesh Patel from Jangir Hardware, phone 9876543210"
4. Voice: "Update lead Ramesh Patel status to Working - Contacted" → reply `YES`
5. Voice: "Delete lead Ramesh Patel" → reply `NO`

Open the **Voice Command Logs** tab to see each transcript, the AI JSON, the status and the result.

---

## Optional (recommended): run the trigger as your own user
By default the Platform Event trigger runs as the **Automated Process** user. To run it as you (records show you as Created By) and process one event at a time, deploy this file
`force-app/main/default/platformEventSubscriberConfigs/VoiceCommandTriggerConfig.platformEventSubscriberConfig-meta.xml`:
```xml
<?xml version="1.0" encoding="UTF-8"?>
<PlatformEventSubscriberConfig xmlns="http://soap.sforce.com/2006/04/metadata">
    <batchSize>1</batchSize>
    <masterLabel>VoiceCommandTriggerConfig</masterLabel>
    <platformEventConsumer>VoiceCommandTrigger</platformEventConsumer>
    <user>your.username@example.com</user>
</PlatformEventSubscriberConfig>
```

## Add more objects / fields
Edit the `ALLOWED` map (and `DEFAULT_READ`) at the top of `VoiceCommandExecutor.cls`. The AI prompt is built from this map automatically, including picklist values.

## Troubleshooting
| Problem | Check |
|---|---|
| No reply at all | `getWebhookInfo` → `last_error_message`. 401 = secret mismatch. 404 = wrong URL or Apex class not enabled on the Site. |
| Webhook OK but nothing happens | Debug log for the **Site Guest User** (publish error?). If needed, give the guest profile *Create* on the Voice Command platform event. Make sure your chat id is in Allowed Chat Ids. |
| Job errors | Setup → **Apex Jobs**. Add a debug trace flag for the **Automated Process** user (Setup → Debug Logs → New → Automated Process). |
| "Unauthorized endpoint" | Remote Site Settings `Telegram_API` / `Groq_API` must be active. |
| Groq 4xx `model_decommissioned` | Put a current model name in *Groq Chat Model*. |

## Before using this in production
- Write test classes (HttpCalloutMock for Telegram/Groq). Production deploys need 75% coverage.
- Move the token and key from Custom Metadata into **Named Credentials / External Credentials**.
- Keep the whitelist small, and keep the YES confirmation for update/delete.

---

# LinkedIn Publisher for Salesforce

Create a **LinkedIn Post** record in Salesforce and publish it to your LinkedIn profile, either right away or on a schedule.

## Quick setup
1. Create an app at https://www.linkedin.com/developers → add the products **Sign In with LinkedIn using OpenID Connect** and **Share on LinkedIn**.
2. Put the Client ID in `force-app/main/default/authproviders/LinkedInStd.authprovider-meta.xml` (or create the Auth Provider in Setup), deploy, then enter the **Client Secret** in Setup → Auth. Providers → `LinkedInStd`.
3. Add the Salesforce callback URL `https://<your-my-domain>.my.salesforce.com/services/authcallback/LinkedInStd` to the LinkedIn app's *Authorized redirect URLs*.
4. Setup → Named Credentials → External Credentials → `LinkedIn` → authenticate the principal.
5. `sf org assign permset --name LinkedIn_Post_Access --target-org <your-org>`
6. Create a `LinkedIn_Post__c` record and publish it with `LinkedInPublisher`, or schedule `LinkedInPostScheduler`.

Step-by-step guide, troubleshooting and the API check script: [`linkedin-integration-docs/`](linkedin-integration-docs/).
