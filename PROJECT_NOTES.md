# Project Notes

Salesforce DX project with three integrations. Code lives in `force-app/main/default`; guides are in `docs/`.

## 1. Telegram Voice Bot
Voice or text messages in Telegram create, read, update or delete Salesforce records.

- **Apex classes:** TelegramWebhookResource, TelegramClient, TelegramReplyJob, VoiceCommandJob, VoiceCommandExecutor, GroqClient, VoiceBotConfig, VoiceBotTestResource
- **Trigger:** VoiceCommandTrigger
- **Objects:** Voice_Command__e (platform event), Voice_Command_Log__c, Voice_Bot_Config__mdt
- **Site / page / profile:** VoiceBot, VoiceBotHome, VoiceBot Profile
- **Permission set:** Voice_Bot_Admin
- **Remote sites:** Telegram_API, Groq_API

## 2. LinkedIn Publisher
Publishes LinkedIn_Post__c records to LinkedIn, now or on a schedule.

- **Apex classes:** LinkedInPublisher, LinkedInPostScheduler, LinkedInPublisherTest
- **Object:** LinkedIn_Post__c
- **Auth providers:** LinkedIn, LinkedInStd
- **Credentials:** LinkedIn (External + Named Credential)
- **Permission set:** LinkedIn_Post_Access

## 3. Voice CRM Agent: Agentforce + Phone Calls (02-12-2026)
Call +1 737 250 8034; the Agentforce agent creates, finds and updates Leads, Contacts, Accounts and Opportunities and answers by voice (Twilio).

- **Apex classes (agent actions):** VoiceAgentExecutorAdapter, VoiceAgentActionSupport, VoiceAgentCreateRecordAction, VoiceAgentFindRecordsAction, VoiceAgentUpdateRecordAction
- **Apex classes (caller flow, 03-12-2026):** VoiceCallerService, VoiceCallerIdentifyAction, VoiceCallerFindAction, VoiceCallerCreateAction, VoiceCallerUpdateAction, VoiceCallerDeleteAction (test: VoiceCallerActionsTest). The agent first identifies the caller as one Account (name or phone; asks for phone if several match), then only works with that Account: create Account (Parent = caller), Contact or Opportunity; count, update and delete the caller's Contacts and Opportunities.
- **Apex classes (phone line):** TwilioVoiceResource, AgentforceAgentClient, TwilioRequestValidator, VoicePhoneSettings
- **Test classes:** VoiceAgentActionsTest, TwilioVoiceResourceTest
- **Agent:** Voice_CRM_Agent (aiAuthoringBundles, aiAgents, aiAgentDefinitionVersions #1 and #2)
- **Objects:** Voice_Phone_Settings__c (custom setting), Voice_Call__c (call log), Voice_Caller_Session__c (identified caller + token)
- **Credentials:** Agentforce_Agent_API (External + Named Credential)
- **Permission sets:** Voice_Agent_Actions, Voice_Phone_Guest, Voice_Phone_Admin
- **Outside the repo (set up in the org / Twilio):** External Client App "Voice Phone Agent", Twilio trial number and inbound webhook
- **Guide:** `docs/Voice CRM Agent (Phone Calls) - Step-by-Step Build Guide.pdf`

## 4. Document OCR: Aadhaar / PAN / Resume to JSON (09-12-2026)
Free, in-browser OCR (Tesseract.js + PDF.js + mammoth.js in a hidden Visualforce iframe). Apex parses the text into JSON and saves it to a Long Text Area field. No API key, no callout; the file never leaves the browser.

- **LWC:** documentOcrExtractor (record page)
- **Visualforce page:** DocumentOcrEngine
- **Static resources:** OcrEngine, OcrTesseract, OcrTesseractEng, OcrPdfJs, OcrMammoth
- **Apex classes:** DocumentOcrController, DocumentTextParser, AadhaarTextParser, PanTextParser, ResumeTextParser, OcrTextUtils (test: DocumentOcrControllerTest)
- **Fields:** Contact.Extracted_Document_JSON__c, Lead.Extracted_Document_JSON__c
- **Permission set:** Document_OCR_User
- **Guide:** `docs/Document OCR/Document OCR - How It Works.md`

## How each integration authenticates (why only LinkedIn has an Auth Provider)
Rule: **Auth Provider** = a person must log in once in a browser (OAuth user login). **External + Named Credential** = Salesforce's encrypted store for calls Salesforce *makes*. **Inbound webhooks** (others calling our Site) cannot use credentials; Apex checks a secret itself.

| Integration | Direction | Login type | Setup used |
| --- | --- | --- | --- |
| LinkedIn | Salesforce → LinkedIn | OAuth with user login (posts as you, token refresh) | Auth Provider `LinkedInStd` + External Credential + Named Credential `LinkedIn` |
| Phone: Agent API | Salesforce → Agentforce Agent API | OAuth client credentials (app key + secret, no login) | External Credential + Named Credential `Agentforce_Agent_API`, no Auth Provider |
| Phone: Twilio webhook | Twilio → Salesforce Site | Twilio signature, or `?key=` for trial requests | None; Apex checks it (`TwilioRequestValidator`, token in `Voice_Phone_Settings__c`) |
| Telegram webhook | Telegram → Salesforce Site | Secret header + allowed chat ID | None; Apex checks it (`TelegramWebhookResource`) |
| Telegram API, Groq API | Salesforce → Telegram / Groq | Fixed API keys (bot token, Groq key) | No credential: keys in Custom Metadata `Voice_Bot_Config__mdt` + Remote Site Settings |

**Open improvement:** the Telegram bot token and Groq key sit unencrypted in Custom Metadata (readable by admins; values are not in git). Moving them to Named Credentials (custom `Authorization` header for Groq, URL token for Telegram) would be the best practice. Not done yet: Telegram code is changed only on request.
