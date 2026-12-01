/**
 * Finds LinkedIn posts that are due (Status = Ready to Post and Scheduled Date has passed,
 * or no Scheduled Date set) and hands them to LinkedInPublisher.
 *
 * Schedule it with the anonymous Apex in schedule.apex.
 */
public with sharing class LinkedInPostScheduler implements Schedulable {

    public void execute(SchedulableContext ctx) {
        Datetime now = System.now();
        List<LinkedIn_Post__c> due = [
            SELECT Id
            FROM LinkedIn_Post__c
            WHERE Status__c = 'Ready to Post'
              AND (Scheduled_Date__c = null OR Scheduled_Date__c <= :now)
            ORDER BY Scheduled_Date__c ASC NULLS FIRST
            LIMIT :LinkedInPublisher.BATCH_SIZE
        ];
        if (due.isEmpty()) {
            return;
        }
        List<Id> ids = new List<Id>();
        for (LinkedIn_Post__c p : due) {
            ids.add(p.Id);
        }
        System.enqueueJob(new LinkedInPublisher(ids));
    }
}