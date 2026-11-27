/**
 * Processes one Telegram message:
 *   voice -> download -> Whisper -> LLM -> JSON command -> Salesforce DML/SOQL -> reply
 *
 * Order matters: all callouts happen BEFORE any DML (Salesforce does not allow
 * a callout after uncommitted DML). The reply is sent by a separate job.
 */
public without sharing class VoiceCommandJob implements Queueable, Database.AllowsCallouts {

    private static final Set<String> YES_WORDS = new Set<String>{ 'yes', 'y', 'yes please', 'confirm', 'ok', 'okay', 'haan', 'han', 'ha', 'haa', 'हाँ', 'हां' };
    private static final Set<String> NO_WORDS  = new Set<String>{ 'no', 'n', 'cancel', 'nahi', 'nahin', 'na', 'नहीं' };

    private static final String HELP_TEXT = String.join(new List<String>{
        '👋 Send me a voice note (English / Hindi / Hinglish). Examples:',
        '• "Create a lead Ramesh Patel from Jangir Hardware, phone 9876543210"',
        '• "Show my latest opportunities"',
        '• "Update opportunity Jangir Shop Deal stage to Closed Won"',
        '• "Delete lead Ramesh Patel"',
        'Updates and deletes always ask you for YES first.'
    }, '\n');

    private final String chatId;
    private final String fileId;
    private final String text;

    public VoiceCommandJob(String chatId, String fileId, String text) {
        this.chatId = chatId;
        this.fileId = fileId;
        this.text = text;
    }

    public void execute(QueueableContext ctx) {
        String reply;
        Voice_Command_Log__c log = new Voice_Command_Log__c(Chat_Id__c = chatId);
        Id ownerId = VoiceBotConfig.defaultOwnerId();
        if (ownerId != null) {
            log.OwnerId = ownerId;
        }

        try {
            // ---- callouts first
            Boolean isVoice = String.isNotBlank(fileId);
            String transcript = isVoice
                ? GroqClient.transcribe(TelegramClient.downloadFile(fileId), 'voice.ogg')
                : text;
            transcript = transcript == null ? '' : transcript.trim();
            log.Transcript__c = transcript.left(5000);

            if (transcript.startsWithIgnoreCase('/start') || transcript.startsWithIgnoreCase('/help')) {
                reply = HELP_TEXT;
                log = null;
            } else if (isConfirmation(transcript)) {
                reply = handleConfirmation(transcript);
                log = null; // the pending log record is updated instead
            } else if (String.isBlank(transcript)) {
                reply = '🙉 I could not hear anything. Please try again.';
                log.Status__c = 'Failed';
                log.Result__c = reply;
            } else {
                String commandJson = GroqClient.parseCommand(transcript);
                log.Command_JSON__c = commandJson == null ? null : commandJson.left(10000);

                // ---- DML / SOQL after all callouts
                VoiceCommandExecutor.Result r = VoiceCommandExecutor.run(commandJson);
                log.Status__c = r.status;
                log.Target_Record_Id__c = r.recordId;
                log.Result__c = r.message.left(5000);
                reply = (isVoice ? '🎙️ You said: "' + transcript + '"\n\n' : '') + r.message;
            }
        } catch (Exception e) {
            reply = '❌ ' + e.getMessage();
            if (log != null) {
                log.Status__c = 'Failed';
                log.Result__c = (e.getMessage() + '\n' + e.getStackTraceString()).left(5000);
            }
        }

        if (log != null) {
            try {
                insert log;
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Could not save Voice_Command_Log__c: ' + e.getMessage());
            }
        }

        // Callout not allowed after DML in this transaction -> send reply in a new job
        System.enqueueJob(new TelegramReplyJob(chatId, reply));
    }

    private String handleConfirmation(String answer) {
        return confirm(chatId, answer);
    }

    /**
     * Runs or cancels the newest pending update/delete for this chat (YES / NO).
     * Public so the Postman test endpoint (VoiceBotTestResource) can reuse it.
     */
    public static String confirm(String chatId, String answer) {
        Datetime cutoff = Datetime.now().addMinutes(-VoiceCommandExecutor.CONFIRM_WINDOW_MINUTES);
        List<Voice_Command_Log__c> pending = [
            SELECT Id, Command_JSON__c, Target_Record_Id__c
            FROM Voice_Command_Log__c
            WHERE Chat_Id__c = :chatId
              AND Status__c = 'Pending Confirmation'
              AND CreatedDate >= :cutoff
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        if (pending.isEmpty()) {
            return 'Nothing is waiting for your confirmation (requests expire after '
                + VoiceCommandExecutor.CONFIRM_WINDOW_MINUTES + ' minutes).';
        }

        Voice_Command_Log__c p = pending[0];
        if (YES_WORDS.contains(normalize(answer))) {
            try {
                p.Result__c = VoiceCommandExecutor.executeConfirmed(p.Command_JSON__c, p.Target_Record_Id__c).left(5000);
                p.Status__c = 'Done';
            } catch (Exception e) {
                p.Result__c = ('❌ ' + e.getMessage()).left(5000);
                p.Status__c = 'Failed';
            }
        } else {
            p.Result__c = '👍 Cancelled. Nothing was changed.';
            p.Status__c = 'Cancelled';
        }
        update p;
        return p.Result__c;
    }

    public static Boolean isConfirmation(String s) {
        String n = normalize(s);
        return YES_WORDS.contains(n) || NO_WORDS.contains(n);
    }

    private static String normalize(String s) {
        return s == null ? '' : s.toLowerCase().replaceAll('[.!?,।]', '').trim();
    }
}
