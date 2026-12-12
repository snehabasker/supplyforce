trigger SupplierTrigger on Supplier__c(after insert, after update) {
    if (Trigger.isInsert) {
        SupplierTriggerHandler.afterInsert(Trigger.new);
    } else {
        SupplierTriggerHandler.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}
