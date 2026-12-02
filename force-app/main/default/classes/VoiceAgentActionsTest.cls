@IsTest
private class VoiceAgentActionsTest {

    // ---------- Create ----------

    @IsTest
    static void createLeadSucceeds() {
        VoiceAgentCreateRecordAction.Request req = new VoiceAgentCreateRecordAction.Request();
        req.objectName = 'lead';
        req.fieldValuesJson = '{"FirstName":"Ravi","LastName":"Shah","Company":"Voice Test Co"}';

        Test.startTest();
        VoiceAgentCreateRecordAction.Response res =
            VoiceAgentCreateRecordAction.createRecords(new List<VoiceAgentCreateRecordAction.Request>{ req })[0];
        Test.stopTest();

        Assert.isTrue(res.success, res.message);
        Assert.isNotNull(res.recordId);
        Assert.areEqual(1, [SELECT COUNT() FROM Lead WHERE LastName = 'Shah' AND Company = 'Voice Test Co']);
    }

    @IsTest
    static void createRejectsUnsupportedObject() {
        VoiceAgentCreateRecordAction.Request req = new VoiceAgentCreateRecordAction.Request();
        req.objectName = 'Case';
        req.fieldValuesJson = '{"Subject":"x"}';

        VoiceAgentCreateRecordAction.Response res =
            VoiceAgentCreateRecordAction.createRecords(new List<VoiceAgentCreateRecordAction.Request>{ req })[0];

        Assert.isFalse(res.success);
        Assert.isTrue(res.message.contains('not supported'), res.message);
    }

    @IsTest
    static void createRejectsBadJsonAndUnknownFields() {
        VoiceAgentCreateRecordAction.Request badJson = new VoiceAgentCreateRecordAction.Request();
        badJson.objectName = 'Account';
        badJson.fieldValuesJson = 'Name = Acme';

        VoiceAgentCreateRecordAction.Request badField = new VoiceAgentCreateRecordAction.Request();
        badField.objectName = 'Account';
        badField.fieldValuesJson = '{"Name":"Acme","NotARealField__c":"x"}';

        List<VoiceAgentCreateRecordAction.Response> res = VoiceAgentCreateRecordAction.createRecords(
            new List<VoiceAgentCreateRecordAction.Request>{ badJson, badField });

        Assert.isFalse(res[0].success);
        Assert.isTrue(res[0].message.contains('JSON object'), res[0].message);
        Assert.isFalse(res[1].success);
        Assert.isTrue(res[1].message.contains('NotARealField__c'), res[1].message);
        Assert.areEqual(0, [SELECT COUNT() FROM Account]);
    }

    // ---------- Find ----------

    @IsTest
    static void findAccountReturnsMatch() {
        Account acc = new Account(Name = 'Voice Test Acme');
        insert acc;
        Test.setFixedSearchResults(new List<Id>{ acc.Id }); // in case the executor uses SOSL

        VoiceAgentFindRecordsAction.Request req = new VoiceAgentFindRecordsAction.Request();
        req.objectName = 'Accounts';
        req.searchText = 'Voice Test Acme';

        Test.startTest();
        VoiceAgentFindRecordsAction.Response res =
            VoiceAgentFindRecordsAction.findRecords(new List<VoiceAgentFindRecordsAction.Request>{ req })[0];
        Test.stopTest();

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(1, res.matchCount, res.message);
        Assert.isTrue(res.recordsJson.contains(acc.Id), res.recordsJson);
    }

    @IsTest
    static void findRejectsShortSearchText() {
        VoiceAgentFindRecordsAction.Request req = new VoiceAgentFindRecordsAction.Request();
        req.objectName = 'Contact';
        req.searchText = 'a';

        VoiceAgentFindRecordsAction.Response res =
            VoiceAgentFindRecordsAction.findRecords(new List<VoiceAgentFindRecordsAction.Request>{ req })[0];

        Assert.isFalse(res.success);
        Assert.areEqual(0, res.matchCount);
    }

    // ---------- Update ----------

    @IsTest
    static void updateContactById() {
        Contact con = new Contact(LastName = 'Patel');
        insert con;

        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Contact';
        req.recordId = con.Id;
        req.fieldValuesJson = '{"Phone":"9876543210"}';

        Test.startTest();
        VoiceAgentUpdateRecordAction.Response res =
            VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];
        Test.stopTest();

        Assert.isTrue(res.success, res.message);
        Assert.areEqual('9876543210', [SELECT Phone FROM Contact WHERE Id = :con.Id].Phone);
    }

    @IsTest
    static void updateBySearchTextWithSingleMatch() {
        Account acc = new Account(Name = 'Voice Single Match Ltd');
        insert acc;
        Test.setFixedSearchResults(new List<Id>{ acc.Id });

        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Account';
        req.searchText = 'Voice Single Match';
        req.fieldValuesJson = '{"Industry":"Technology"}';

        Test.startTest();
        VoiceAgentUpdateRecordAction.Response res =
            VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];
        Test.stopTest();

        Assert.isTrue(res.success, res.message);
        Assert.areEqual('Technology', [SELECT Industry FROM Account WHERE Id = :acc.Id].Industry);
    }

    @IsTest
    static void updateAmbiguousSearchChangesNothing() {
        List<Account> accs = new List<Account>{
            new Account(Name = 'Voice Twin One'),
            new Account(Name = 'Voice Twin Two')
        };
        insert accs;
        Test.setFixedSearchResults(new List<Id>{ accs[0].Id, accs[1].Id });

        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Account';
        req.searchText = 'Voice Twin';
        req.fieldValuesJson = '{"Industry":"Banking"}';

        Test.startTest();
        VoiceAgentUpdateRecordAction.Response res =
            VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];
        Test.stopTest();

        Assert.isFalse(res.success);
        Assert.isTrue(res.needsClarification, res.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Account WHERE Industry = 'Banking']);
    }

    @IsTest
    static void updateRejectsIdOfWrongObject() {
        Account acc = new Account(Name = 'Voice Wrong Type');
        insert acc;

        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Contact';
        req.recordId = acc.Id;
        req.fieldValuesJson = '{"Phone":"123"}';

        VoiceAgentUpdateRecordAction.Response res =
            VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];

        Assert.isFalse(res.success);
        Assert.isTrue(res.message.contains('is not a Contact'), res.message);
    }

    // ---------- Picklists and exact-name matching (from real phone calls) ----------

    @IsTest
    static void createRejectsInvalidPicklistValue() {
        // A call misheard "create" as "skating", and "Skating" was saved as Industry.
        VoiceAgentCreateRecordAction.Request req = new VoiceAgentCreateRecordAction.Request();
        req.objectName = 'Account';
        req.fieldValuesJson = '{"Name":"Voice Picklist Co","Industry":"Skating"}';

        VoiceAgentCreateRecordAction.Response res =
            VoiceAgentCreateRecordAction.createRecords(new List<VoiceAgentCreateRecordAction.Request>{ req })[0];

        Assert.isFalse(res.success, res.message);
        Assert.isTrue(res.message.contains('not a valid Industry') && res.message.contains('Technology'), res.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Account WHERE Name = 'Voice Picklist Co']);
    }

    @IsTest
    static void picklistValueCaseIsNormalized() {
        VoiceAgentCreateRecordAction.Request req = new VoiceAgentCreateRecordAction.Request();
        req.objectName = 'Account';
        req.fieldValuesJson = '{"Name":"Voice Case Co","Industry":"technology"}';

        VoiceAgentCreateRecordAction.Response res =
            VoiceAgentCreateRecordAction.createRecords(new List<VoiceAgentCreateRecordAction.Request>{ req })[0];

        Assert.isTrue(res.success, res.message);
        Assert.areEqual('Technology', [SELECT Industry FROM Account WHERE Name = 'Voice Case Co'].Industry);
    }

    @IsTest
    static void updatePrefersExactNameOverPartialMatches() {
        // A call said "update Bunty" while "Bunty" and "Claude Bunty" both existed.
        List<Account> accs = new List<Account>{
            new Account(Name = 'Voice Bunty'),
            new Account(Name = 'Claude Voice Bunty')
        };
        insert accs;
        Test.setFixedSearchResults(new List<Id>{ accs[0].Id, accs[1].Id });

        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Account';
        req.searchText = 'voice bunty';
        req.fieldValuesJson = '{"Phone":"2373237373"}';

        Test.startTest();
        VoiceAgentUpdateRecordAction.Response res =
            VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];
        Test.stopTest();

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(accs[0].Id, res.recordId);
        Assert.areEqual('2373237373', [SELECT Phone FROM Account WHERE Id = :accs[0].Id].Phone);
        Assert.isNull([SELECT Phone FROM Account WHERE Id = :accs[1].Id].Phone);
    }

    @IsTest
    static void findPointsOutExactNameMatch() {
        List<Account> accs = new List<Account>{
            new Account(Name = 'Voice Bunty'),
            new Account(Name = 'Claude Voice Bunty')
        };
        insert accs;
        Test.setFixedSearchResults(new List<Id>{ accs[0].Id, accs[1].Id });

        VoiceAgentFindRecordsAction.Request req = new VoiceAgentFindRecordsAction.Request();
        req.objectName = 'Account';
        req.searchText = 'Voice Bunty';
        VoiceAgentFindRecordsAction.Response res =
            VoiceAgentFindRecordsAction.findRecords(new List<VoiceAgentFindRecordsAction.Request>{ req })[0];

        Assert.areEqual(2, res.matchCount, res.message);
        Assert.isTrue(res.message.contains('Exact name match: Voice Bunty (' + accs[0].Id + ')'), res.message);
    }

    // ---------- Access checks (the executor itself writes in system mode) ----------

    private static User minimumAccessUser() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Minimum Access - Salesforce' LIMIT 1];
        String uniq = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            ProfileId = p.Id, LastName = 'NoAccess', Alias = 'noacc',
            Email = 'noaccess' + uniq + '@example.com', Username = 'noaccess' + uniq + '@example.com.voicetest',
            TimeZoneSidKey = 'Asia/Kolkata', LocaleSidKey = 'en_IN',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        insert u;
        return u;
    }

    @IsTest
    static void createDeniedWithoutObjectPermission() {
        User u = minimumAccessUser();
        VoiceAgentCreateRecordAction.Request req = new VoiceAgentCreateRecordAction.Request();
        req.objectName = 'Lead';
        req.fieldValuesJson = '{"LastName":"Blocked","Company":"No Access Co"}';

        VoiceAgentCreateRecordAction.Response res;
        System.runAs(u) {
            res = VoiceAgentCreateRecordAction.createRecords(new List<VoiceAgentCreateRecordAction.Request>{ req })[0];
        }

        Assert.isFalse(res.success, res.message);
        Assert.isTrue(res.message.contains('permission'), res.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Lead WHERE Company = 'No Access Co']);
    }

    @IsTest
    static void updateDeniedWithoutObjectPermission() {
        Account acc = new Account(Name = 'Voice Protected Account');
        insert acc;
        User u = minimumAccessUser();

        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Account';
        req.recordId = acc.Id;
        req.fieldValuesJson = '{"Industry":"Banking"}';

        VoiceAgentUpdateRecordAction.Response res;
        System.runAs(u) {
            res = VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];
        }

        Assert.isFalse(res.success, res.message);
        Assert.isTrue(res.message.contains('permission'), res.message);
        Assert.isNull([SELECT Industry FROM Account WHERE Id = :acc.Id].Industry);
    }

    @IsTest
    static void updateDeniedWithoutRecordAccess() {
        // Record-level check, called directly: a record Id the user cannot see
        // has no UserRecordAccess row with edit access.
        Account acc = new Account(Name = 'Voice Record Access');
        insert acc;
        delete acc; // gone for everyone, so no edit access
        try {
            VoiceAgentExecutorAdapter.checkAccess('update', 'Account', new Map<String, Object>{ 'Industry' => 'Banking' }, acc.Id);
            Assert.fail('Expected access to be denied');
        } catch (VoiceBotConfig.VoiceBotException e) {
            Assert.isTrue(e.getMessage().contains('do not have access'), e.getMessage());
        }
    }

    @IsTest
    static void updateNeedsIdOrSearchText() {
        VoiceAgentUpdateRecordAction.Request req = new VoiceAgentUpdateRecordAction.Request();
        req.objectName = 'Lead';
        req.fieldValuesJson = '{"Status":"Working - Contacted"}';

        VoiceAgentUpdateRecordAction.Response res =
            VoiceAgentUpdateRecordAction.updateRecords(new List<VoiceAgentUpdateRecordAction.Request>{ req })[0];

        Assert.isFalse(res.success);
        Assert.isFalse(res.needsClarification);
    }
}
