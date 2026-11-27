/**
 * Runs (as the Automated Process user, or the user set in PlatformEventSubscriberConfig)
 * after the webhook publishes a Voice_Command__e. Each event becomes one Queueable job,
 * because callouts are not allowed directly in a trigger.
 */
trigger VoiceCommandTrigger on Voice_Command__e (after insert) {
    for (Voice_Command__e evt : Trigger.new) {
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            // Remaining events are re-delivered in a new trigger run from the checkpoint below
            break;
        }
        System.enqueueJob(new VoiceCommandJob(evt.Chat_Id__c, evt.File_Id__c, evt.Message_Text__c));
        EventBus.TriggerContext.currentContext().setResumeCheckpoint(evt.ReplayId);
    }
}
