/**
 * Sends the reply to Telegram in its own transaction (no DML before the callout).
 */
public without sharing class TelegramReplyJob implements Queueable, Database.AllowsCallouts {

    private final String chatId;
    private final String text;

    public TelegramReplyJob(String chatId, String text) {
        this.chatId = chatId;
        this.text = text;
    }

    public void execute(QueueableContext ctx) {
        TelegramClient.sendMessage(chatId, text);
    }
}
