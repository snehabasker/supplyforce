@IsTest
private class SupplierRiskSyncTest {
    static Supplier__c supplier(String name, String lei) {
        return new Supplier__c(Name = name, LEI__c = lei);
    }

    static Supplier__c reload(Id id) {
        return [
            SELECT Risk_Score__c, Own_Risk__c, Inherited_Risk__c, Sanctioned__c, Top_Risk_Signal__c,
                Top_Risk_Detail__c, Country__c, Risk_Synced_At__c, Risk_Sync_Error__c, Risk_Band__c
            FROM Supplier__c
            WHERE Id = :id
        ];
    }

    @IsTest
    static void insertingSuppliersSyncsTheirRisk() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        Supplier__c rosneft = supplier('Rosneft', SupplyGraphMock.SANCTIONED_LEI);
        Supplier__c asml = supplier('ASML', SupplyGraphMock.INHERITED_LEI);

        Test.startTest();
        insert new List<Supplier__c>{ rosneft, asml };
        Test.stopTest(); // runs the queued sync

        Assert.areEqual(2, mock.requested.size(), 'one job, one callout per supplier');
        Supplier__c r = reload(rosneft.Id);
        Assert.areEqual(1.000, r.Risk_Score__c);
        Assert.isTrue(r.Sanctioned__c);
        Assert.areEqual('SANCTIONED', r.Top_Risk_Signal__c);
        Assert.areEqual('High', r.Risk_Band__c);
        Assert.areEqual('RU', r.Country__c);
        Assert.isNotNull(r.Risk_Synced_At__c);
        Assert.isNull(r.Risk_Sync_Error__c);

        Supplier__c a = reload(asml.Id);
        Assert.areEqual(0.083, a.Risk_Score__c);
        Assert.areEqual(0.083, a.Inherited_Risk__c);
        Assert.isFalse(a.Sanctioned__c);
        Assert.areEqual('Low', a.Risk_Band__c);
    }

    @IsTest
    static void aFailedLookupKeepsTheLastGoodValuesAndRecordsWhy() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier('Ghost Co', SupplyGraphMock.UNKNOWN_LEI);
        s.Risk_Score__c = 0.4;
        insert s;
        SupplierTriggerHandler.bypass = false;
        SupplyGraphMock.install();

        Test.startTest();
        SupplierRiskSync.enqueue(new Set<Id>{ s.Id });
        Test.stopTest();

        Supplier__c r = reload(s.Id);
        Assert.areEqual(0.400, r.Risk_Score__c, 'the last good score is kept');
        Assert.isNull(r.Risk_Synced_At__c);
        Assert.isTrue(r.Risk_Sync_Error__c.contains('404'), r.Risk_Sync_Error__c);
    }

    @IsTest
    static void aSuccessfulSyncClearsAnEarlierError() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier('TSMC', SupplyGraphMock.CLEAN_LEI);
        s.Risk_Sync_Error__c = 'SupplyGraph unreachable: earlier outage';
        insert s;
        SupplierTriggerHandler.bypass = false;
        SupplyGraphMock.install();

        Test.startTest();
        SupplierRiskSync.enqueue(new Set<Id>{ s.Id });
        Test.stopTest();

        Supplier__c r = reload(s.Id);
        Assert.isNull(r.Risk_Sync_Error__c);
        Assert.isTrue(r.Risk_Score__c == 0);
        Assert.isNull(r.Top_Risk_Signal__c);
    }

    @IsTest
    static void onlyAnLeiChangeTriggersAResync() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier('ASML', SupplyGraphMock.INHERITED_LEI);
        insert s;
        SupplierTriggerHandler.bypass = false;
        SupplyGraphMock mock = SupplyGraphMock.install();

        Test.startTest();
        s.Name = 'ASML Holding';
        update s; // no LEI change: nothing queued
        Assert.areEqual(0, Limits.getQueueableJobs());
        s.LEI__c = SupplyGraphMock.SANCTIONED_LEI;
        update s;
        Assert.areEqual(1, Limits.getQueueableJobs());
        Test.stopTest();

        Assert.areEqual(new List<String>{ '/api/companies/' + SupplyGraphMock.SANCTIONED_LEI }, mock.requested);
        Assert.isTrue(reload(s.Id).Sanctioned__c);
    }

    @IsTest
    static void bulkSyncChainsWhatExceedsTheCalloutBudget() {
        Integer n = SupplierRiskSync.MAX_CALLOUTS + 3;
        List<Supplier__c> rows = new List<Supplier__c>();
        for (Integer i = 0; i < n; i++) {
            rows.add(supplier('Bulk ' + i, 'TESTSF' + String.valueOf(i).leftPad(12, '0') + '00'));
        }
        SupplyGraphMock mock = SupplyGraphMock.install();

        Test.startTest();
        insert rows;
        Test.stopTest();

        Assert.areEqual(SupplierRiskSync.MAX_CALLOUTS, mock.requested.size());
        Assert.areEqual(3, SupplierRiskSync.chainedInTest.size(), 'the rest goes to a chained job');
        // Every synced row got a (404) error recorded rather than being skipped silently.
        Assert.areEqual(
            SupplierRiskSync.MAX_CALLOUTS,
            [SELECT COUNT() FROM Supplier__c WHERE Risk_Sync_Error__c LIKE '%404%']
        );
    }

    @IsTest
    static void enqueueIgnoresEmptyInput() {
        Assert.isNull(SupplierRiskSync.enqueue(new Set<Id>()));
        Assert.isNull(SupplierRiskSync.enqueue(null));
        Assert.areEqual(0, Limits.getQueueableJobs());
    }

    @IsTest
    static void leiFormatIsEnforcedOnSave() {
        Supplier__c bad = supplier('Bad', 'not-an-lei');
        Database.SaveResult result = Database.insert(bad, false);
        Assert.isFalse(result.isSuccess());
        Assert.areEqual('LEI__c', result.getErrors()[0].getFields()[0]);
        Supplier__c missing = supplier('Missing', null);
        Assert.isFalse(Database.insert(missing, false).isSuccess(), 'an LEI is required');
    }
}
