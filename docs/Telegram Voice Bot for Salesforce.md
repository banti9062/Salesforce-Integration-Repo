# Telegram Voice Bot for Salesforce

Nov 27, 2026

## Overview

A Telegram voice note now creates, reads, updates or deletes Salesforce records, live in the org since 2026-11-27. You speak to the bot @SalesforceVoiceAssistant_bot in English, Hindi or Hinglish; Salesforce turns the audio into a safe command, runs it and replies in the chat.

- **Objects:** Lead, Contact, Account, Opportunity (a fixed whitelist of fields)
- **Safety:** update and delete wait for a YES reply within 10 minutes; only allowed chat ids are served
- **Cost:** free stack: Telegram Bot API, Groq free tier (Whisper speech-to-text + `openai/gpt-oss-120b`), a Salesforce Developer org with a public Site
- **Audit:** every request is saved as a Voice Command Log record (transcript, AI JSON, status, result)

## How it works

```
1. Voice note in Telegram
      You speak to @SalesforceVoiceAssistant_bot; Telegram calls the webhook
        ↓
2. Site webhook (guest user)
      TelegramWebhookResource checks secret and chat id, returns 200 at once
        ↓
3. Platform Event Voice_Command__e
      VoiceCommandTrigger enqueues one VoiceCommandJob per message
        ↓
4. VoiceCommandJob: callouts first
      Download audio, Groq Whisper gives text, Groq LLM gives a JSON command
        ↓
5. VoiceCommandExecutor: whitelist check
      Create and read run now; update and delete wait for YES
        ↓
6. Voice_Command_Log__c saved
      Transcript, AI JSON, status and result for every request
        ↓
7. TelegramReplyJob
      Sends the answer in a new job, since no callout may follow DML
        ↓
   reply lands back in the Telegram chat
```

The webhook only validates and publishes an event, so Telegram gets its 200 fast; the heavy work runs in background jobs. A YES or NO reply goes through the same path and completes the pending log record.

## What was built

| Component | Type | Job |
| --- | --- | --- |
| `TelegramWebhookResource` | Apex REST (`/telegram/webhook`) | Public endpoint; checks secret + chat id, publishes the event, returns 200 |
| `Voice_Command__e` | Platform Event | Hands the message from the guest user to a background process |
| `VoiceCommandTrigger` | Apex trigger | Enqueues one `VoiceCommandJob` per event |
| `VoiceCommandJob` | Queueable + callouts | Download audio, transcribe, parse, execute, save log |
| `GroqClient` | Apex class | Whisper transcription + LLM text-to-JSON |
| `TelegramClient` | Apex class | Download voice file, send reply |
| `VoiceCommandExecutor` | Apex class | Whitelist check, safe SOQL/DML, YES confirmation |
| `TelegramReplyJob` | Queueable | Sends the reply (no callout after DML) |
| `VoiceBotConfig` + `Voice_Bot_Config__mdt` | Class + Custom Metadata | Bot token, Groq key, secret, chat ids, owner, model |
| `Voice_Command_Log__c` + tab | Custom object | Audit trail and pending confirmations |
| Site `voicebot` + `VoiceBotHome` page + `VoiceBot Profile` | Site, VF page, guest profile | Public URL; guest may run the webhook class and publish the event |
| `Telegram_API`, `Groq_API` | Remote Site Settings | Allow the callouts |
| `Voice_Bot_Admin` | Permission set | Access to the log object and tab |

## Setup process

The whole setup took one session; two problems came up and were fixed on the way.

1. **Validate:** a dry-run deploy compiled all 30 components with no errors.
2. **Deploy:** `sf project deploy start --source-dir force-app`, then assigned the `Voice_Bot_Admin` permission set.
3. **Public Site:** created Site `voicebot` as metadata. The org had no `InMaintenance` page, so a small `VoiceBotHome` Visualforce page was added as the Site's pages.
4. **Guest access:** `VoiceBot Profile` got access to `TelegramWebhookResource` and Create on `Voice_Command__e`.
5. **Credentials:** created the bot in @BotFather and a key in the Groq console.
6. **Config record:** deployed `Voice_Bot_Config.Default` with token, Groq key, a random webhook secret, allowed chat id and default owner. Deployed from a temp folder so secrets stay out of git.
7. **Webhook:** called Telegram `setWebhook` with the Site URL `/voicebot/services/apexrest/telegram/webhook` and the secret token.
8. **Fix:** the first test failed with `model_not_found`: Groq retired `llama-3.3-70b-versatile`. The default model was changed to `openai/gpt-oss-120b`.
9. **Test:** "show latest leads" returned 5 leads; then a real voice note created a lead from Telegram.

## Key Apex code

The excerpts below are the core of each step; full sources are in `force-app/main/default/classes`.

**1. Webhook: validate and hand off (runs as Site guest user)**

```apex
@RestResource(urlMapping='/telegram/webhook')
global without sharing class TelegramWebhookResource {
    @HttpPost
    global static void handleUpdate() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        res.statusCode = 200;
        String expected = VoiceBotConfig.get().Webhook_Secret__c;
        String received = header(req, 'X-Telegram-Bot-Api-Secret-Token');
        if (String.isBlank(expected) || received != expected) { res.statusCode = 401; return; }

        Map<String, Object> msg = (Map<String, Object>)
            ((Map<String, Object>) JSON.deserializeUntyped(req.requestBody.toString())).get('message');
        String chatId = String.valueOf(((Map<String, Object>) msg.get('chat')).get('id'));
        if (!VoiceBotConfig.isAllowedChat(chatId)) return;

        Map<String, Object> voice = (Map<String, Object>) msg.get('voice');
        EventBus.publish(new Voice_Command__e(
            Chat_Id__c = chatId,
            File_Id__c = voice == null ? null : (String) voice.get('file_id'),
            Message_Text__c = (String) msg.get('text')));
    }
}
```

**2. Trigger: one Queueable per event**

```apex
trigger VoiceCommandTrigger on Voice_Command__e (after insert) {
    for (Voice_Command__e evt : Trigger.new) {
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) break;
        System.enqueueJob(new VoiceCommandJob(evt.Chat_Id__c, evt.File_Id__c, evt.Message_Text__c));
        EventBus.TriggerContext.currentContext().setResumeCheckpoint(evt.ReplayId);
    }
}
```

**3. Job: all callouts first, then DML, reply in a new job**

```apex
public void execute(QueueableContext ctx) {
    String transcript = String.isNotBlank(fileId)
        ? GroqClient.transcribe(TelegramClient.downloadFile(fileId), 'voice.ogg')
        : text;
    String commandJson = GroqClient.parseCommand(transcript);          // callout
    VoiceCommandExecutor.Result r = VoiceCommandExecutor.run(commandJson); // DML / SOQL
    insert new Voice_Command_Log__c(Chat_Id__c = chatId, Transcript__c = transcript,
        Command_JSON__c = commandJson, Status__c = r.status, Result__c = r.message,
        Target_Record_Id__c = r.recordId);
    System.enqueueJob(new TelegramReplyJob(chatId, r.message)); // no callout after DML
}
```

**4. Executor: whitelist and bind variables (the AI never writes SOQL)**

```apex
public static final Map<String, List<String>> ALLOWED = new Map<String, List<String>>{
    'Lead'        => new List<String>{ 'Name', 'FirstName', 'LastName', 'Company', 'Email', 'Phone', 'Status', 'LeadSource', 'Description' },
    'Contact'     => new List<String>{ 'Name', 'FirstName', 'LastName', 'Email', 'Phone', 'Title', 'Description' },
    'Account'     => new List<String>{ 'Name', 'Phone', 'Industry', 'Website', 'Description' },
    'Opportunity' => new List<String>{ 'Name', 'StageName', 'CloseDate', 'Amount', 'Description' }
};

// search: each field checked against ALLOWED, each value bound
conditions.add(f + ' LIKE :' + bindName);
binds.put(bindName, '%' + value + '%');
Database.queryWithBinds(soql, binds, AccessLevel.SYSTEM_MODE);

// update / delete: only prepared, saved as "Pending Confirmation"
return new Result('Pending Confirmation', 'Reply YES to confirm or NO to cancel', target.Id);
```

**5. The JSON the AI must return**

```json
{"action":"create|read|update|delete|unknown","object":"Lead",
 "match":{"Name":"Ramesh Patel"},"fields":{"Status":"Working - Contacted"},
 "returnFields":["Phone"],"reply":""}
```

## Example commands

| You say | Action | What happens |
| --- | --- | --- |
| "Create a lead Ramesh Patel from Jangir Hardware, phone 9876543210" | create | Lead inserted at once, link sent back |
| "Show my latest opportunities" | read | Latest 5 records with stage, amount, close date |
| "Update lead Ramesh Patel status to Working - Contacted" | update | Bot shows the change, waits for YES (10 min) |
| "Delete lead Ramesh Patel" | delete | Bot asks for YES; NO cancels; deleted records go to the Recycle Bin |
| `/help` | help | Lists example commands |

**Safety rules**

- The webhook rejects any request without the secret header (HTTP 401), and ignores chats not in Allowed Chat Ids.
- The AI only returns JSON; Apex checks every object and field against `ALLOWED` and binds every value.
- More than one match for an update or delete = the bot lists them and asks you to be more specific.

## Next steps

- [ ] Write test classes with `HttpCalloutMock` (75% coverage needed for production)
- [ ] Rotate the bot token (`/revoke` in @BotFather) and the Groq key, then update the config record
- [ ] Move secrets from Custom Metadata to Named / External Credentials
- [ ] Phase 2: WhatsApp, then phone calls via Twilio using the same Apex logic
