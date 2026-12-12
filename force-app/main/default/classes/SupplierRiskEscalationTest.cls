/**
 * Tests the Supplier_Risk_Escalation record-triggered flow through real DML.
 * The sync trigger is bypassed so the tests set risk scores directly.
 */
@IsTest
private class SupplierRiskEscalationTest {
    static Integer riskCases(Id supplierId) {
        return [SELECT COUNT() FROM Case WHERE Supplier__c = :supplierId];
    }

    static Supplier__c supplier(Decimal score, Boolean sanctioned) {
        return new Supplier__c(
            Name = 'Escalation Co',
            LEI__c = '5299001234567890AB12',
            Risk_Score__c = score,
            Own_Risk__c = score,
            Inherited_Risk__c = 0,
            Sanctioned__c = sanctioned,
            Top_Risk_Detail__c = 'DISRUPTION (0.600): factory fire'
        );
    }

    @IsTest
    static void highRiskOnCreateOpensOneCaseLinkedToSupplierAndBuyer() {
        SupplierTriggerHandler.bypass = true;
        Account buyer = new Account(Name = 'Buyer Inc');
        insert buyer;
        Supplier__c s = supplier(0.6, false);
        s.Buyer__c = buyer.Id;
        insert s;

        Case c = [SELECT Subject, Priority, AccountId, Description FROM Case WHERE Supplier__c = :s.Id];
        Assert.areEqual('Medium', c.Priority);
        Assert.areEqual(buyer.Id, c.AccountId);
        Assert.isTrue(c.Subject.startsWith('Supplier risk 0.6'), c.Subject);
        Assert.isTrue(c.Description.contains('factory fire'), c.Description);
        Assert.isTrue(c.Description.contains('5299001234567890AB12'), c.Description);
    }

    @IsTest
    static void sanctionedSupplierGetsHighPriority() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier(1.0, true);
        insert s;
        Assert.areEqual('High', [SELECT Priority FROM Case WHERE Supplier__c = :s.Id].Priority);
    }

    @IsTest
    static void lowRiskOpensNoCase() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier(0.49, false);
        insert s;
        Assert.areEqual(0, riskCases(s.Id));
        s.Risk_Score__c = null;
        update s;
        Assert.areEqual(0, riskCases(s.Id), 'a blank score is not high risk');
    }

    @IsTest
    static void crossingTheThresholdOnUpdateOpensACase() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier(0.2, false);
        insert s;
        s.Risk_Score__c = 0.5;
        update s;
        Assert.areEqual(1, riskCases(s.Id), 'exactly 0.5 counts as high');
    }

    @IsTest
    static void stayingHighDoesNotOpenAnotherCase() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier(0.7, false);
        insert s;
        s.Risk_Score__c = 0.9;
        update s;
        Assert.areEqual(1, riskCases(s.Id));
    }

    @IsTest
    static void dipAndRecoveryWithAnOpenCaseDoesNotDuplicate() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier(0.7, false);
        insert s;
        s.Risk_Score__c = 0.1;
        update s;
        s.Risk_Score__c = 0.8;
        update s;
        Assert.areEqual(1, riskCases(s.Id));
    }

    @IsTest
    static void newRiseAfterTheCaseIsClosedOpensANewCase() {
        SupplierTriggerHandler.bypass = true;
        Supplier__c s = supplier(0.7, false);
        insert s;
        Case first = [SELECT Id FROM Case WHERE Supplier__c = :s.Id];
        first.Status = closedStatus();
        update first;

        s.Risk_Score__c = 0.1;
        update s;
        s.Risk_Score__c = 0.8;
        update s;
        Assert.areEqual(2, riskCases(s.Id));
    }

    @IsTest
    static void bulkInsertOpensOneCasePerHighRiskSupplier() {
        SupplierTriggerHandler.bypass = true;
        List<Supplier__c> rows = new List<Supplier__c>();
        for (Integer i = 0; i < 200; i++) {
            Supplier__c s = supplier(Math.mod(i, 2) == 0 ? 0.9 : 0.1, false);
            s.LEI__c = 'TESTSF' + String.valueOf(i).leftPad(12, '0') + '00';
            rows.add(s);
        }
        insert rows;
        Assert.areEqual(100, [SELECT COUNT() FROM Case WHERE Supplier__c != null]);
    }

    /** Org-independent: whatever the org calls its closed status (it may be translated). */
    static String closedStatus() {
        return [SELECT ApiName FROM CaseStatus WHERE IsClosed = true LIMIT 1].ApiName;
    }
}
