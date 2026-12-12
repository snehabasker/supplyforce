/**
 * The Supplier Risk Agent runs as a dedicated agent user whose only grants come from the
 * Supplier_Risk_Agent permission set. These tests pin what that set must (and must not) allow.
 */
@IsTest
private class AgentAccessTest {
    static ObjectPermissions objectAccess(String permissionSet, String sobjectType) {
        List<ObjectPermissions> rows = [
            SELECT PermissionsRead, PermissionsCreate, PermissionsEdit, PermissionsDelete
            FROM ObjectPermissions
            WHERE Parent.Name = :permissionSet AND SobjectType = :sobjectType
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    @IsTest
    static void namedCredentialCalloutsNeedUserExternalCredentialRead() {
        // Regression: without it the agent's live lookup failed with "You don't have read
        // permissions on the User External Credential object" (admins have it implicitly).
        for (String ps : new List<String>{ 'Supplier_Risk_Agent', 'Supplier_Risk_Manager' }) {
            ObjectPermissions p = objectAccess(ps, 'UserExternalCredential');
            Assert.isNotNull(p, ps + ' must grant UserExternalCredential');
            Assert.isTrue(p.PermissionsRead, ps);
        }
        Assert.areEqual(
            2,
            [
                SELECT COUNT()
                FROM SetupEntityAccess
                WHERE Parent.Name IN ('Supplier_Risk_Agent', 'Supplier_Risk_Manager')
                    AND SetupEntityType = 'ExternalCredentialParameter'
            ],
            'both sets map to the SupplyGraph principal'
        );
    }

    @IsTest
    static void agentIsReadOnlyOnSuppliersAndAccounts() {
        for (String sobjectType : new List<String>{ 'Supplier__c', 'Account' }) {
            ObjectPermissions p = objectAccess('Supplier_Risk_Agent', sobjectType);
            Assert.isTrue(p.PermissionsRead, sobjectType);
            Assert.isFalse(p.PermissionsCreate || p.PermissionsEdit || p.PermissionsDelete, sobjectType + ' must be read-only');
        }
        Assert.isNull(objectAccess('Supplier_Risk_Agent', 'Case'), 'the agent does not touch cases');
        Assert.areEqual(
            0,
            [
                SELECT COUNT()
                FROM FieldPermissions
                WHERE Parent.Name = 'Supplier_Risk_Agent' AND PermissionsEdit = true
            ],
            'no editable field'
        );
    }

    @IsTest
    static void agentCanRunExactlyTheTwoRiskActions() {
        Set<Id> classIds = new Set<Id>();
        for (SetupEntityAccess a : [
            SELECT SetupEntityId
            FROM SetupEntityAccess
            WHERE Parent.Name = 'Supplier_Risk_Agent' AND SetupEntityType = 'ApexClass'
        ]) {
            classIds.add(a.SetupEntityId);
        }
        Set<String> classes = new Set<String>();
        for (ApexClass c : [SELECT Name FROM ApexClass WHERE Id IN :classIds]) {
            classes.add(c.Name);
        }
        Assert.areEqual(new Set<String>{ 'GetSupplierRiskAction', 'ListRiskySuppliersAction' }, classes);
    }
}
