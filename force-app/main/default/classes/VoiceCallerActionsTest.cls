@IsTest
private class VoiceCallerActionsTest {

    @TestSetup
    static void setup() {
        Account jangir = new Account(Name = 'Jangir Hardware', Phone = '+91 98765 43210');
        Account jangir2 = new Account(Name = 'Jangir Hardware Pune', Phone = '022 1111 2222');
        Account other = new Account(Name = 'Other Co', Phone = '5550001111');
        insert new List<Account>{ jangir, jangir2, other };
        insert new List<Contact>{
            new Contact(FirstName = 'Ramesh', LastName = 'Patel', AccountId = jangir.Id),
            new Contact(FirstName = 'Suresh', LastName = 'Patel', AccountId = jangir.Id),
            new Contact(FirstName = 'Anil', LastName = 'Mehta', AccountId = jangir.Id),
            new Contact(FirstName = 'Outside', LastName = 'Person', AccountId = other.Id)
        };
        insert new Opportunity(Name = 'Glue Order', StageName = 'Prospecting', CloseDate = Date.today().addDays(30), AccountId = jangir.Id);
    }

    private static Account acc(String name) {
        return [SELECT Id, Name FROM Account WHERE Name = :name];
    }

    private static VoiceCallerIdentifyAction.Response identify(String nameOrPhone, String phone, List<Id> soslIds) {
        Test.setFixedSearchResults(soslIds);
        VoiceCallerIdentifyAction.Request req = new VoiceCallerIdentifyAction.Request();
        req.nameOrPhone = nameOrPhone;
        req.phone = phone;
        return VoiceCallerIdentifyAction.identify(new List<VoiceCallerIdentifyAction.Request>{ req })[0];
    }

    private static String tokenFor(String accountName) {
        Account a = acc(accountName);
        VoiceCallerIdentifyAction.Response r = identify(accountName, null, new List<Id>{ a.Id });
        Assert.areEqual('identified', r.status, r.message);
        return r.sessionToken;
    }

    // ---------- identify ----------

    @IsTest
    static void identifyByNameWelcomesCaller() {
        Account a = acc('Jangir Hardware');
        VoiceCallerIdentifyAction.Response r = identify('Jangir Hardware', null, new List<Id>{ a.Id });
        Assert.areEqual('identified', r.status);
        Assert.areEqual('Welcome Jangir Hardware! What would you like to do?', r.message);
        Assert.isTrue(String.isNotBlank(r.sessionToken));
        Assert.areEqual(1, [SELECT COUNT() FROM Voice_Caller_Session__c WHERE Account__c = :a.Id]);
    }

    @IsTest
    static void identifyAsksPhoneWhenSeveralMatch() {
        List<Id> both = new List<Id>{ acc('Jangir Hardware').Id, acc('Jangir Hardware Pune').Id };
        VoiceCallerIdentifyAction.Response r = identify('Jangir', null, both);
        Assert.areEqual('need_phone', r.status);
        Assert.isTrue(r.message.contains('phone number'), r.message);
        Assert.areEqual('', r.sessionToken);

        VoiceCallerIdentifyAction.Response r2 = identify('Jangir', '98765 43210', both);
        Assert.areEqual('identified', r2.status, r2.message);
        Assert.areEqual('Jangir Hardware', r2.accountName);
    }

    @IsTest
    static void identifyByPhoneOnly() {
        VoiceCallerIdentifyAction.Response r = identify('9876543210', null, new List<Id>{ acc('Jangir Hardware').Id });
        Assert.areEqual('identified', r.status, r.message);
        Assert.areEqual('Jangir Hardware', r.accountName);
    }

    @IsTest
    static void identifyFallsBackToSoqlWhenSearchIndexIsBehind() {
        VoiceCallerIdentifyAction.Response byName = identify('Other', null, new List<Id>());
        Assert.areEqual('identified', byName.status, byName.message);
        Assert.areEqual('Other Co', byName.accountName);

        VoiceCallerIdentifyAction.Response byPhone = identify('555 000 1111', null, new List<Id>());
        Assert.areEqual('identified', byPhone.status, byPhone.message);
        Assert.areEqual('Other Co', byPhone.accountName);
    }

    @IsTest
    static void identifyUnderstandsSentences() {
        Assert.areEqual('Jangir', VoiceCallerService.cleanName('My name is Jangir'));
        Assert.areEqual('Jangir Hardware', VoiceCallerService.cleanName('Hi, this is Jangir Hardware'));
        Assert.areEqual('', VoiceCallerService.cleanName('My phone number is 98765 43210'));

        VoiceCallerIdentifyAction.Response r = identify('My phone number is 98765 43210', null, new List<Id>{ acc('Jangir Hardware').Id });
        Assert.areEqual('identified', r.status, r.message);
        Assert.areEqual('Jangir Hardware', r.accountName);
    }

    @IsTest
    static void identifyNotFound() {
        Assert.areEqual('not_found', identify('Nobody Ltd', null, new List<Id>()).status);
        Assert.areEqual('not_found', identify('Jangir', '1234567', new List<Id>{ acc('Jangir Hardware').Id }).status);
        Assert.areEqual('not_found', identify('  ', null, new List<Id>()).status);
    }

    // ---------- session ----------

    @IsTest
    static void actionsNeedValidToken() {
        VoiceCallerFindAction.Request req = new VoiceCallerFindAction.Request();
        req.sessionToken = 'not-a-real-token';
        req.objectName = 'Contact';
        VoiceCallerFindAction.Response r = VoiceCallerFindAction.find(new List<VoiceCallerFindAction.Request>{ req })[0];
        Assert.isFalse(r.success);
        Assert.isTrue(r.message.contains('identify you'), r.message);
    }

    // ---------- find / count ----------

    @IsTest
    static void countsOnlyCallersContacts() {
        VoiceCallerFindAction.Request req = new VoiceCallerFindAction.Request();
        req.sessionToken = tokenFor('Jangir Hardware');
        req.objectName = 'contacts';
        VoiceCallerFindAction.Response r = VoiceCallerFindAction.find(new List<VoiceCallerFindAction.Request>{ req })[0];
        Assert.isTrue(r.success, r.message);
        Assert.areEqual(3, r.totalCount);
        Assert.isTrue(r.message.startsWith('You have 3 contacts'), r.message);
        Assert.isFalse(r.message.contains('Outside'), r.message);

        req.objectName = 'Opportunity';
        req.searchText = 'Glue';
        r = VoiceCallerFindAction.find(new List<VoiceCallerFindAction.Request>{ req })[0];
        Assert.areEqual(1, r.totalCount, r.message);

        req.objectName = 'Lead';
        r = VoiceCallerFindAction.find(new List<VoiceCallerFindAction.Request>{ req })[0];
        Assert.isFalse(r.success);
    }

    // ---------- create ----------

    @IsTest
    static void createsChildRecordsUnderCaller() {
        String token = tokenFor('Jangir Hardware');
        Id parentId = acc('Jangir Hardware').Id;

        List<VoiceCallerCreateAction.Request> reqs = new List<VoiceCallerCreateAction.Request>();
        for (List<String> pair : new List<List<String>>{
                new List<String>{ 'Account', '{"Name":"Jangir Branch"}' },
                new List<String>{ 'Contact', '{"Name":"Kiran Rao","Phone":"9000000000"}' },
                new List<String>{ 'Opportunity', '{"Name":"Big Order","StageName":"prospecting","CloseDate":"2027-01-31","Amount":"50000"}' } }) {
            VoiceCallerCreateAction.Request r = new VoiceCallerCreateAction.Request();
            r.sessionToken = token;
            r.objectName = pair[0];
            r.fieldValuesJson = pair[1];
            reqs.add(r);
        }
        List<VoiceCallerCreateAction.Response> res = VoiceCallerCreateAction.create(reqs);
        for (VoiceCallerCreateAction.Response r : res) {
            Assert.isTrue(r.success, r.message);
        }
        Assert.areEqual(parentId, [SELECT ParentId FROM Account WHERE Name = 'Jangir Branch'].ParentId);
        Contact c = [SELECT FirstName, LastName, AccountId FROM Contact WHERE LastName = 'Rao'];
        Assert.areEqual('Kiran', c.FirstName);
        Assert.areEqual(parentId, c.AccountId);
        Opportunity o = [SELECT AccountId, StageName, Amount, CloseDate FROM Opportunity WHERE Name = 'Big Order'];
        Assert.areEqual(parentId, o.AccountId);
        Assert.areEqual('Prospecting', o.StageName);
        Assert.areEqual(50000, o.Amount);
        Assert.areEqual(Date.newInstance(2027, 1, 31), o.CloseDate);
    }

    @IsTest
    static void createAsksForMissingFields() {
        VoiceCallerCreateAction.Request r = new VoiceCallerCreateAction.Request();
        r.sessionToken = tokenFor('Jangir Hardware');
        r.objectName = 'Opportunity';
        r.fieldValuesJson = '{"Name":"Small Order"}';
        VoiceCallerCreateAction.Response res = VoiceCallerCreateAction.create(new List<VoiceCallerCreateAction.Request>{ r })[0];
        Assert.isFalse(res.success);
        Assert.areEqual('StageName,CloseDate', res.missingFields);
        Assert.isTrue(res.message.contains('stage and close date'), res.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Opportunity WHERE Name = 'Small Order']);
    }

    @IsTest
    static void createRejectsBlockedFieldsAndBadValues() {
        String token = tokenFor('Jangir Hardware');
        VoiceCallerCreateAction.Request owner = new VoiceCallerCreateAction.Request();
        owner.sessionToken = token;
        owner.objectName = 'Contact';
        owner.fieldValuesJson = '{"LastName":"X","AccountId":"001000000000000AAA"}';
        VoiceCallerCreateAction.Request badDate = new VoiceCallerCreateAction.Request();
        badDate.sessionToken = token;
        badDate.objectName = 'Opportunity';
        badDate.fieldValuesJson = '{"Name":"D","StageName":"Prospecting","CloseDate":"next friday"}';
        VoiceCallerCreateAction.Request badStage = new VoiceCallerCreateAction.Request();
        badStage.sessionToken = token;
        badStage.objectName = 'Opportunity';
        badStage.fieldValuesJson = '{"Name":"D","StageName":"Skating","CloseDate":"2027-01-01"}';
        VoiceCallerCreateAction.Request lead = new VoiceCallerCreateAction.Request();
        lead.sessionToken = token;
        lead.objectName = 'Lead';
        lead.fieldValuesJson = '{"LastName":"L"}';

        List<VoiceCallerCreateAction.Response> res = VoiceCallerCreateAction.create(
            new List<VoiceCallerCreateAction.Request>{ owner, badDate, badStage, lead });
        Assert.isTrue(res[0].message.contains('cannot set AccountId'), res[0].message);
        Assert.isTrue(res[1].message.contains('not a valid'), res[1].message);
        Assert.isTrue(res[2].message.contains('Skating'), res[2].message);
        Assert.isFalse(res[3].success);
    }

    // ---------- update ----------

    @IsTest
    static void updatesOnlyCallersRecords() {
        String token = tokenFor('Jangir Hardware');

        VoiceCallerUpdateAction.Request byName = new VoiceCallerUpdateAction.Request();
        byName.sessionToken = token;
        byName.objectName = 'Contact';
        byName.searchText = 'Anil';
        byName.fieldValuesJson = '{"Title":"Manager"}';

        VoiceCallerUpdateAction.Request ambiguous = new VoiceCallerUpdateAction.Request();
        ambiguous.sessionToken = token;
        ambiguous.objectName = 'Contact';
        ambiguous.searchText = 'Patel';
        ambiguous.fieldValuesJson = '{"Title":"Owner"}';

        VoiceCallerUpdateAction.Request outsider = new VoiceCallerUpdateAction.Request();
        outsider.sessionToken = token;
        outsider.objectName = 'Contact';
        outsider.recordId = [SELECT Id FROM Contact WHERE LastName = 'Person'].Id;
        outsider.fieldValuesJson = '{"Title":"Hacked"}';

        VoiceCallerUpdateAction.Request opp = new VoiceCallerUpdateAction.Request();
        opp.sessionToken = token;
        opp.objectName = 'Opportunity';
        opp.recordId = [SELECT Id FROM Opportunity WHERE Name = 'Glue Order'].Id;
        opp.fieldValuesJson = '{"StageName":"Closed Won","Amount":"1,200"}';

        List<VoiceCallerUpdateAction.Response> res = VoiceCallerUpdateAction.updateRecords(
            new List<VoiceCallerUpdateAction.Request>{ byName, ambiguous, outsider, opp });

        Assert.isTrue(res[0].success, res[0].message);
        Assert.areEqual('Manager', [SELECT Title FROM Contact WHERE LastName = 'Mehta'].Title);
        Assert.isTrue(res[1].needsClarification);
        Assert.isTrue(res[1].message.contains('Ramesh Patel') && res[1].message.contains('Suresh Patel'), res[1].message);
        Assert.isFalse(res[2].success);
        Assert.isNull([SELECT Title FROM Contact WHERE LastName = 'Person'].Title);
        Assert.isTrue(res[3].success, res[3].message);
        Assert.areEqual(1200, [SELECT Amount FROM Opportunity WHERE Name = 'Glue Order'].Amount);
    }

    // ---------- delete ----------

    @IsTest
    static void deleteGivesOptionsThenDeletes() {
        String token = tokenFor('Jangir Hardware');

        VoiceCallerDeleteAction.Request req = new VoiceCallerDeleteAction.Request();
        req.sessionToken = token;
        req.objectName = 'Contact';
        req.searchText = 'Patel';
        VoiceCallerDeleteAction.Response r = VoiceCallerDeleteAction.deleteRecords(new List<VoiceCallerDeleteAction.Request>{ req })[0];
        Assert.isFalse(r.success);
        Assert.isTrue(r.needsClarification);
        Assert.areEqual(4, [SELECT COUNT() FROM Contact]);

        req.searchText = 'Ramesh Patel';
        r = VoiceCallerDeleteAction.deleteRecords(new List<VoiceCallerDeleteAction.Request>{ req })[0];
        Assert.isTrue(r.success, r.message);
        Assert.areEqual(0, [SELECT COUNT() FROM Contact WHERE FirstName = 'Ramesh']);

        req.objectName = 'Opportunity';
        req.searchText = 'Glue Order';
        r = VoiceCallerDeleteAction.deleteRecords(new List<VoiceCallerDeleteAction.Request>{ req })[0];
        Assert.isTrue(r.success, r.message);

        VoiceCallerDeleteAction.Request outsider = new VoiceCallerDeleteAction.Request();
        outsider.sessionToken = token;
        outsider.objectName = 'Contact';
        outsider.recordId = [SELECT Id FROM Contact WHERE LastName = 'Person'].Id;
        r = VoiceCallerDeleteAction.deleteRecords(new List<VoiceCallerDeleteAction.Request>{ outsider })[0];
        Assert.isFalse(r.success);
        Assert.areEqual(1, [SELECT COUNT() FROM Contact WHERE LastName = 'Person']);
    }
}
