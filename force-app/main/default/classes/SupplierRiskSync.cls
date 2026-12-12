/**
 * Pulls each supplier's risk from SupplyGraph and writes it onto Supplier__c.
 *
 * Queueable because triggers cannot make callouts. All callouts happen before any DML (a
 * callout after uncommitted work is not allowed), at most MAX_CALLOUTS per job; the rest is
 * chained into a new job. A failed lookup keeps the last good risk values and records the
 * reason in Risk_Sync_Error__c, so a failure is visible on the record and never silent.
 *
 * Runs in system mode on purpose: risk fields are read-only for users (see the
 * Supplier_Risk_Manager permission set) and only this job may write them.
 */
public without sharing class SupplierRiskSync implements Queueable, Database.AllowsCallouts {
    @TestVisible
    private static final Integer MAX_CALLOUTS = 50;
    /** The ids a test-context run would have chained (chaining is not allowed in tests). */
    @TestVisible
    private static List<Id> chainedInTest;

    private final List<Id> supplierIds;

    public SupplierRiskSync(List<Id> supplierIds) {
        this.supplierIds = supplierIds == null ? new List<Id>() : new List<Id>(supplierIds);
    }

    /** Enqueue a sync for these suppliers, if the transaction still has a queueable slot. */
    public static Id enqueue(Set<Id> supplierIds) {
        if (supplierIds == null || supplierIds.isEmpty()) {
            return null;
        }
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            System.debug(LoggingLevel.WARN, 'No queueable slot left; ' + supplierIds.size() + ' suppliers not synced');
            return null;
        }
        return System.enqueueJob(new SupplierRiskSync(new List<Id>(supplierIds)));
    }

    public void execute(QueueableContext ctx) {
        List<Id> batch = new List<Id>();
        List<Id> later = new List<Id>();
        for (Id i : supplierIds) {
            if (batch.size() < MAX_CALLOUTS) {
                batch.add(i);
            } else {
                later.add(i);
            }
        }
        syncNow(batch);
        if (!later.isEmpty()) {
            if (Test.isRunningTest()) {
                chainedInTest = later;
            } else {
                System.enqueueJob(new SupplierRiskSync(later));
            }
        }
    }

    /** Callouts for every supplier first, then one partial-success update. */
    @TestVisible
    private static void syncNow(List<Id> ids) {
        if (ids.isEmpty()) {
            return;
        }
        List<Supplier__c> suppliers = [SELECT Id, LEI__c FROM Supplier__c WHERE Id IN :ids WITH SYSTEM_MODE];
        SupplyGraphClient client = new SupplyGraphClient();
        Datetime syncedAt = Datetime.now();
        for (Supplier__c s : suppliers) {
            try {
                apply(s, client.getCompanyRisk(s.LEI__c), syncedAt);
            } catch (SupplyGraphClient.SupplyGraphException e) {
                s.Risk_Sync_Error__c = e.getMessage().abbreviate(255);
            }
        }
        List<Database.SaveResult> results = Database.update(suppliers, false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                System.debug(
                    LoggingLevel.ERROR,
                    'Supplier ' + suppliers[i].Id + ' risk not saved: ' + results[i].getErrors()[0].getMessage()
                );
            }
        }
    }

    @TestVisible
    private static void apply(Supplier__c s, CompanyRisk risk, Datetime syncedAt) {
        s.Risk_Score__c = risk.score;
        s.Own_Risk__c = risk.ownRisk;
        s.Inherited_Risk__c = risk.inheritedRisk;
        s.Sanctioned__c = risk.sanctioned;
        s.Top_Risk_Signal__c = risk.topSignal == null ? null : risk.topSignal.abbreviate(40);
        s.Top_Risk_Detail__c = risk.topDetail == null ? null : risk.topDetail.abbreviate(255);
        if (String.isNotBlank(risk.country) && risk.country.length() == 2) {
            s.Country__c = risk.country;
        }
        s.Risk_Synced_At__c = syncedAt;
        s.Risk_Sync_Error__c = null;
    }
}
