# Handoff: Telegram Voice Bot for Salesforce

## Goal
Send a voice note (Telegram first, WhatsApp later) and have Salesforce create, read, update or delete records.
Phase 2 (later): call a phone number and have the bot answer (Twilio trial + the same Apex logic).

## Stack (all free)
- Telegram Bot API (webhook)
- Groq free tier: `whisper-large-v3-turbo` (speech to text) + a Llama chat model (text to JSON command)
- Salesforce Developer org / sandbox, with a public Site for the webhook endpoint

## Architecture
1. `TelegramWebhookResource` (Apex REST `/telegram/webhook`, runs as the Site guest user) checks the secret token and chat id, then publishes `Voice_Command__e` and returns 200.
2. `VoiceCommandTrigger` (runs as the Automated Process user) enqueues one `VoiceCommandJob` per event.
3. `VoiceCommandJob` (Queueable + callouts): download audio → `GroqClient.transcribe` → `GroqClient.parseCommand` → `VoiceCommandExecutor.run`, then saves a `Voice_Command_Log__c` record.
   - All callouts happen before any DML.
   - The reply is sent by `TelegramReplyJob`, because a callout isn't allowed after DML.
4. `VoiceCommandExecutor` checks the command against the `ALLOWED` whitelist (Lead, Contact, Account, Opportunity) and builds SOQL with bind variables.
   - create / read run immediately.
   - update / delete are saved as "Pending Confirmation" and only run after the user replies YES within 10 minutes.
5. Config lives in Custom Metadata `Voice_Bot_Config__mdt` record `Default`: bot token, Groq key, webhook secret, allowed chat ids, default owner id, chat model.

## Status
- The code is written and its XML has been checked, but it has NOT been deployed or compiled yet.
- Next steps:
  1. Deploy: `sf project deploy start --source-dir force-app`
  2. Fix any compile errors.
  3. Follow the README setup steps 4–7.
  4. Write test classes using HttpCalloutMock.

## Ask Claude Code to
Read README.md and this file, deploy to the target org, fix compile errors, then help me finish the setup and testing.
