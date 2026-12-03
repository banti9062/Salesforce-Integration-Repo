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
