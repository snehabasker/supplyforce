/**
 * Starts a SupplyGraph risk sync for suppliers that are new or whose LEI changed.
 * The sync itself only writes risk fields, never LEI__c, so it cannot re-trigger itself.
 */
public with sharing class SupplierTriggerHandler {
    /** Set by bulk loads and tests that want to write risk fields without a sync. */
    public static Boolean bypass = false;

    public static void afterInsert(List<Supplier__c> rows) {
        enqueueFor(rows, null);
    }

    public static void afterUpdate(List<Supplier__c> rows, Map<Id, Supplier__c> oldById) {
        enqueueFor(rows, oldById);
    }

    @TestVisible
    private static Set<Id> needingSync(List<Supplier__c> rows, Map<Id, Supplier__c> oldById) {
        Set<Id> ids = new Set<Id>();
        for (Supplier__c s : rows) {
            Boolean leiChanged = oldById == null || oldById.get(s.Id).LEI__c != s.LEI__c;
            if (leiChanged && SupplyGraphClient.isValidLei(s.LEI__c)) {
                ids.add(s.Id);
            }
        }
        return ids;
    }

    private static void enqueueFor(List<Supplier__c> rows, Map<Id, Supplier__c> oldById) {
        if (bypass) {
            return;
        }
        SupplierRiskSync.enqueue(needingSync(rows, oldById));
    }
}
