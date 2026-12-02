# Handoff: Voice CRM Agent, step 1 (Agentforce agent with Apex actions)

## Goal
Expose the existing `VoiceCommandExecutor` (from the Telegram voice bot) to an
Agentforce agent as three Apex `@InvocableMethod` actions, deploy them to a
free **Agentforce Developer Edition** org, and test them in Agentforce Builder.

Out of scope for this step: Telegram, Groq, the Salesforce Site, the Platform
Event, the Queueable, Twilio. Delete is out of scope too (only create, find, update).

## What is in this folder

| File | Purpose |
|---|---|
| `classes/VoiceAgentExecutorAdapter.cls` | **The only class that calls `VoiceCommandExecutor`.** Has one marked wire-up block. |
| `classes/VoiceAgentActionSupport.cls` | Object whitelist, field-JSON parsing and field-name check, record-Id check, formatting. |
| `classes/VoiceAgentCreateRecordAction.cls` | Action "Create CRM Record". |
| `classes/VoiceAgentFindRecordsAction.cls` | Action "Find CRM Records". Its `search()` is reused by update. |
| `classes/VoiceAgentUpdateRecordAction.cls` | Action "Update CRM Record". By Id, or by search text that must match exactly one record; otherwise returns `needsClarification=true` and changes nothing. |
| `classes/VoiceAgentActionsTest.cls` | 10 tests. They run the real executor (no mocks). |
| `permissionsets/Voice_Agent_Actions.permissionset-meta.xml` | Apex class access for the three action classes. |

All classes are `with sharing`. API version is 65.0; change the `-meta.xml`
files to match `sourceApiVersion` in `sfdx-project.json` if needed.

## Steps for Claude Code

### 1. Target org
- Use the **existing** Techwize Mangalam Developer Edition org, the same org where the Telegram bot runs. Agentforce is already licensed there, and `VoiceCommandExecutor` is already deployed. No new org and no dependency copying.
- Use that org's existing CLI alias. Wherever this note says `agentforce-de`, put that alias instead.
- Copy `force-app/` from this folder into the existing SFDX project (merge, don't overwrite).
- Because this is the live bot's org, any change to `VoiceCommandExecutor` (step 2) must leave the Telegram flow working. Run its existing tests before and after.

### 2. Wire the adapter (the important part)
Open `VoiceCommandExecutor.cls` and rewrite the block marked `WIRE-UP POINT` in
`VoiceAgentExecutorAdapter.run()` so it calls the real API. The adapter currently
assumes `VoiceCommandExecutor.execute(String commandJson)` returning a JSON string
with `success`, `message`, `recordId`, `records`; that is a guess.

The actions send these commands (adapter adds `confirmed: true` to all of them):
```
create : {"action":"create","object":"Lead","fields":{...}}
find   : {"action":"find","object":"Lead","searchText":"Ravi","limit":5}
update : {"action":"update","object":"Lead","recordId":"00Q...","fields":{...}}
```
Rules:
- If the executor's JSON command shape uses different keys (e.g. `operation`, `sobject`, `data`), map them **inside the adapter**, not in the action classes.
- **Confirmation:** in the Telegram flow, update/delete are parked until the user replies YES. Agentforce handles confirmation itself, so the adapter must reach a path that applies the change immediately. If the executor has no such path, add one (e.g. an overload or a `confirmed` flag) **without changing the Telegram behaviour**. Run the executor's existing tests afterwards.
- If the executor has no "find" operation, implement find in the adapter (SOSL `FIND :text IN NAME FIELDS RETURNING <Object>(Id, Name ...) LIMIT :limit`, `WITH USER_MODE`), keeping the same `Result` shape. Return `Name` so labels read well.
- Keep the executor's own object/field whitelist and user-mode DML as they are.
- The adapter must return a `Result` with `recordId` set for create, and `records` populated for find.

### 3. Deploy and test
```
sf project deploy start --source-dir force-app --target-org agentforce-de
sf apex run test --class-names VoiceAgentActionsTest --result-format human --code-coverage --target-org agentforce-de --wait 10
sf org assign permset --name Voice_Agent_Actions --target-org agentforce-de
```
If a test fails because of executor behaviour (for example its find uses SOQL
`LIKE` with different matching), fix the adapter or the test data, not the
assertions' intent. Tests already call `Test.setFixedSearchResults` so SOSL works.

### 4. Quick smoke test from the CLI (optional)
Anonymous Apex that calls each `VoiceAgent*Action` method once against real data,
then deletes the created record.

## Definition of done
- All 10 tests in `VoiceAgentActionsTest` pass; the executor's existing tests still pass.
- Telegram bot behaviour in the original org is unchanged (same org: the executor tests and a quick Telegram voice note still work after deploy).
- The three actions appear under "Voice CRM Agent" when adding an Apex action in Agentforce Builder.

## Manual steps for Banti (Agentforce Builder, not CLI)
Labels differ a little between the new Agentforce Builder and the legacy builder.

1. Setup → enable Einstein, then Agentforce (Agents).
2. Create a new agent of the **employee** type (internal CRM assistant, runs as the logged-in user, so no agent user needed).
3. Add a subagent (called a "topic" in the legacy builder):
   - **Name:** CRM Records
   - **Description:** Create, find and update Leads, Contacts, Accounts and Opportunities when the user asks.
   - **Instructions:**
     - Only work with Lead, Contact, Account and Opportunity.
     - Before updating a record by name, use Find CRM Records. If more than one record matches, list them and ask which one.
     - If Update CRM Record returns Needs Clarification, show its message and ask the user to pick a record. Never guess.
     - Before calling Update CRM Record, read back the record and the new values and get a clear yes.
     - Pass field values as a JSON object with field API names. Dates are YYYY-MM-DD.
     - For a new Opportunity, ask for StageName and CloseDate if the user didn't give them.
4. Add the three Apex actions. On **Update CRM Record**, turn on the setting that asks the user to confirm before it runs (legacy builder: "Require user confirmation"). Mark the Message outputs to show in the conversation.
5. Test in the builder's preview:
   - "Create a lead Ravi Shah from Acme Traders"
   - "Find accounts called Acme"
   - "Change Ravi Shah's phone to 9876543210"
   - "Update Acme's industry to Technology" (with two Acme accounts, it should ask which one)
   - "Create a case for Acme" (should refuse)
