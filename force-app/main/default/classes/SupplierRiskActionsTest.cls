@IsTest
private class SupplierRiskActionsTest {
    @TestSetup
    static void data() {
        SupplierTriggerHandler.bypass = true;
        Account nvidia = new Account(Name = 'NVIDIA Corporation');
        Account asml = new Account(Name = 'ASML Holding');
        insert new List<Account>{ nvidia, asml };
        insert new List<Supplier__c>{
            row('Rosneft Oil Company', SupplyGraphMock.SANCTIONED_LEI, 1.0, true, nvidia.Id, 'SANCTIONED (1.000): LEI match'),
            row('RN-Kapital', '25340076BE9D5XUK4H54', 0.857, false, nvidia.Id, 'SANCTIONED (0.572): via Rosneft'),
            row('Wistron Corporation', '254900DIEONKUALBFM06', 0.3, false, nvidia.Id, null),
            row('Wistron NeWeb', '5299000000000000WN11', 0.6, false, asml.Id, 'DISRUPTION (0.600): flood'),
            row('Unscored Co', '5299000000000000UN22', null, false, asml.Id, null)
        };
    }

    static Supplier__c row(String name, String lei, Decimal score, Boolean sanctioned, Id buyer, String detail) {
        return new Supplier__c(
            Name = name,
            LEI__c = lei,
            Risk_Score__c = score,
            Sanctioned__c = sanctioned,
            Buyer__c = buyer,
            Top_Risk_Detail__c = detail,
            Risk_Synced_At__c = score == null ? null : Datetime.newInstanceGmt(2026, 12, 1, 9, 30, 0)
        );
    }

    static GetSupplierRiskAction.Result getRisk(String supplier) {
        GetSupplierRiskAction.Request r = new GetSupplierRiskAction.Request();
        r.supplier = supplier;
        return GetSupplierRiskAction.getRisk(new List<GetSupplierRiskAction.Request>{ r })[0];
    }

    // ---- Get Supplier Risk ----

    @IsTest
    static void findsASupplierByLeiInAnyCase() {
        GetSupplierRiskAction.Result r = getRisk('  ' + SupplyGraphMock.SANCTIONED_LEI.toLowerCase() + ' ');
        Assert.isTrue(r.found);
        Assert.areEqual('Rosneft Oil Company', r.supplierName);
        Assert.areEqual(1.000, r.riskScore);
        Assert.isTrue(r.sanctioned);
        Assert.areEqual('High', r.riskBand);
        Assert.isTrue(r.source.contains('synced from SupplyGraph at 2026-12-01 09:30 UTC'), r.source);
    }

    @IsTest
    static void ambiguousNameAsksWhichOneInsteadOfPicking() {
        // Regression: "How risky is ASML?" answered for ASML Hong Kong (the riskiest match) when
        // the user more likely meant ASML Holding, and the agent never mentioned the other match.
        GetSupplierRiskAction.Result r = getRisk('wistron');
        Assert.isFalse(r.found);
        Assert.isNull(r.riskScore, 'no score when it is not clear which supplier is meant');
        Assert.isTrue(r.message.contains('Wistron NeWeb (5299000000000000WN11)'), r.message);
        Assert.isTrue(r.message.contains('Wistron Corporation (254900DIEONKUALBFM06)'), r.message);
        Assert.isTrue(r.message.endsWith('Ask the user which one they mean.'), r.message);
    }

    @IsTest
    static void exactNameWinsOverPartialMatchesAndMentionsThem() {
        SupplierTriggerHandler.bypass = true;
        insert row('Wistron', '5299000000000000WI33', 0.1, false, null, null);
        GetSupplierRiskAction.Result r = getRisk('WISTRON');
        Assert.isTrue(r.found);
        Assert.areEqual('Wistron', r.supplierName, 'the exact match, though it is the least risky');
        Assert.isTrue(r.message.startsWith('Other suppliers also match "WISTRON": '), r.message);
        Assert.isTrue(r.message.contains('Wistron NeWeb') && r.message.contains('Wistron Corporation'), r.message);
    }

    @IsTest
    static void singlePartialMatchIsUsedDirectly() {
        GetSupplierRiskAction.Result r = getRisk('neweb');
        Assert.isTrue(r.found);
        Assert.areEqual('Wistron NeWeb', r.supplierName);
        Assert.areEqual('DISRUPTION (0.600): flood', r.explanation);
        Assert.isNull(r.message);
    }

    @IsTest
    static void unscoredSupplierIsNotFoundAndSaysWhy() {
        GetSupplierRiskAction.Result r = getRisk('Unscored');
        Assert.isFalse(r.found, 'no score means no answer, not a zero');
        Assert.isNull(r.riskScore);
        Assert.areEqual('This supplier has no risk score yet.', r.message);
        Assert.isTrue(r.source.contains('never synced'), r.source);
    }

    @IsTest
    static void aFailedLastSyncIsReportedInTheSource() {
        Supplier__c s = [SELECT Id FROM Supplier__c WHERE Name = 'RN-Kapital'];
        s.Risk_Sync_Error__c = 'SupplyGraph unreachable: timeout';
        SupplierTriggerHandler.bypass = true;
        update s;
        GetSupplierRiskAction.Result r = getRisk('RN-Kapital');
        Assert.isTrue(r.source.contains('the last sync failed: SupplyGraph unreachable'), r.source);
    }

    @IsTest
    static void unknownLeiIsLookedUpLiveInSupplyGraph() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        Test.startTest();
        GetSupplierRiskAction.Result r = getRisk(SupplyGraphMock.INHERITED_LEI);
        Test.stopTest();
        Assert.isTrue(r.found);
        Assert.areEqual('ASML Holding N.V.', r.supplierName);
        Assert.areEqual('Low', r.riskBand);
        Assert.isTrue(r.source.startsWith('SupplyGraph, live'), r.source);
        Assert.isTrue(r.explanation.contains('via ASML HONG KONG LIMITED'), r.explanation);
        Assert.areEqual(1, mock.requested.size());
    }

    @IsTest
    static void liveLookupFailureIsReportedNotInvented() {
        SupplyGraphMock.install();
        Test.startTest();
        GetSupplierRiskAction.Result r = getRisk(SupplyGraphMock.UNKNOWN_LEI);
        Test.stopTest();
        Assert.isFalse(r.found);
        Assert.isNull(r.riskScore);
        Assert.isTrue(r.message.startsWith('SupplyGraph lookup failed'), r.message);
    }

    @IsTest
    static void unknownNameMakesNoCalloutAndAsksForTheLei() {
        SupplyGraphMock mock = SupplyGraphMock.install();
        GetSupplierRiskAction.Result r = getRisk('Acme Widgets');
        Assert.isFalse(r.found);
        Assert.isTrue(r.message.contains('Give its 20-character LEI'), r.message);
        Assert.isTrue(mock.requested.isEmpty());
    }

    @IsTest
    static void blankOrNullRequestIsHandled() {
        Assert.areEqual('No supplier was given.', getRisk('   ').message);
        List<GetSupplierRiskAction.Result> rs = GetSupplierRiskAction.getRisk(
            new List<GetSupplierRiskAction.Request>{ null }
        );
        Assert.isFalse(rs[0].found);
    }

    @IsTest
    static void bandMatchesTheFormulaThresholds() {
        Assert.areEqual('Unknown', GetSupplierRiskAction.band(null));
        Assert.areEqual('High', GetSupplierRiskAction.band(0.5));
        Assert.areEqual('Medium', GetSupplierRiskAction.band(0.2));
        Assert.areEqual('Low', GetSupplierRiskAction.band(0.199));
    }

    // ---- List Risky Suppliers ----

    static ListRiskySuppliersAction.Result listRisky(String buyer, Decimal minScore, Boolean sanctionedOnly, Integer max) {
        ListRiskySuppliersAction.Request r = new ListRiskySuppliersAction.Request();
        r.buyerAccount = buyer;
        r.minRiskScore = minScore;
        r.sanctionedOnly = sanctionedOnly;
        r.maxResults = max;
        return ListRiskySuppliersAction.listRisky(new List<ListRiskySuppliersAction.Request>{ r })[0];
    }

    @IsTest
    static void defaultsListHighRiskSuppliersHighestFirst() {
        ListRiskySuppliersAction.Result r = listRisky(null, null, null, null);
        Assert.areEqual(3, r.totalMatching);
        Assert.areEqual('Rosneft Oil Company', r.suppliers[0].Name);
        Assert.areEqual('RN-Kapital', r.suppliers[1].Name);
        Assert.isTrue(r.summary.startsWith('3 suppliers with risk >= 0.5:'), r.summary);
        Assert.isTrue(r.summary.contains('Rosneft Oil Company (' + SupplyGraphMock.SANCTIONED_LEI + '), supplier of NVIDIA Corporation'), r.summary);
        Assert.isTrue(r.summary.contains('SANCTIONED'), r.summary);
    }

    @IsTest
    static void sanctionedOnlyIgnoresTheDefaultThreshold() {
        ListRiskySuppliersAction.Result r = listRisky(null, null, true, null);
        Assert.areEqual(1, r.totalMatching);
        Assert.areEqual('Rosneft Oil Company', r.suppliers[0].Name);
        Assert.isTrue(r.summary.startsWith('1 sanctioned suppliers with risk >= 0'), r.summary);
        Assert.isFalse(r.summary.contains('last sync failed'), 'no warning when the last sync succeeded');
    }

    @IsTest
    static void listFlagsSuppliersWhoseLastSyncFailed() {
        // Found by asking the published agent "which suppliers are sanctioned?": the answer
        // gave the score without saying it might be stale.
        Supplier__c s = [SELECT Id FROM Supplier__c WHERE Name = 'Rosneft Oil Company'];
        s.Risk_Sync_Error__c = 'SupplyGraph unreachable: timeout';
        update s;
        String summary = listRisky(null, null, true, null).summary;
        Assert.isTrue(summary.endsWith('[last sync failed; score may be out of date]'), summary);
    }

    @IsTest
    static void filtersByBuyerAccountName() {
        ListRiskySuppliersAction.Result r = listRisky(' asml ', 0, null, null);
        Assert.areEqual(1, r.totalMatching, 'unscored suppliers never match a threshold');
        Assert.areEqual('Wistron NeWeb', r.suppliers[0].Name);
        Assert.isTrue(r.summary.contains('for accounts matching "asml"'), r.summary);
    }

    @IsTest
    static void maxResultsTruncatesButTotalCountsAll() {
        ListRiskySuppliersAction.Result r = listRisky(null, 0, null, 2);
        Assert.areEqual(4, r.totalMatching);
        Assert.areEqual(2, r.suppliers.size());
        Assert.isTrue(r.summary.contains('showing the top 2'), r.summary);
        Assert.areEqual(1, listRisky(null, 0, null, -5).suppliers.size(), 'max results is at least 1');
    }

    @IsTest
    static void noMatchesSaysSo() {
        ListRiskySuppliersAction.Result r = listRisky('Nobody Ltd', null, null, null);
        Assert.areEqual(0, r.totalMatching);
        Assert.areEqual('No suppliers with risk >= 0.5 for accounts matching "Nobody Ltd".', r.summary);
        Assert.isFalse(listRisky(null, null, null, 1000).summary.contains('showing'), 'cap of 50 > 3 rows');
    }

    @IsTest
    static void nullRequestUsesDefaults() {
        List<ListRiskySuppliersAction.Result> rs = ListRiskySuppliersAction.listRisky(
            new List<ListRiskySuppliersAction.Request>{ null }
        );
        Assert.areEqual(3, rs[0].totalMatching);
    }
}
