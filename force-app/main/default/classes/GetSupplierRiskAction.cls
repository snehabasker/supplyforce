/**
 * Agentforce / Flow action: the risk of one supplier, with the reason behind it.
 *
 * Looks in Salesforce first (by LEI, else by name). A valid LEI that is not a Salesforce
 * supplier is looked up live in SupplyGraph. Lookups that fail say so in `message` with
 * found = false; the action never invents a score.
 */
public with sharing class GetSupplierRiskAction {
    @TestVisible
    private static final Integer MAX_NAME_MATCHES = 5;

    public class Request {
        @InvocableVariable(
            label='Supplier name or LEI'
            description='The supplier to look up: its name as the user wrote it, or its 20-character LEI.'
            required=true
        )
        public String supplier;
    }

    public class Result {
        @InvocableVariable(label='Found' description='True when a risk was found for the supplier.')
        public Boolean found = false;
        @InvocableVariable(label='Supplier name')
        public String supplierName;
        @InvocableVariable(label='LEI' description='Legal Entity Identifier of the supplier.')
        public String lei;
        @InvocableVariable(label='Risk score' description='SupplyGraph total risk from 0 (none) to 1 (maximum).')
        public Decimal riskScore;
        @InvocableVariable(label='Risk band' description='High (>= 0.5), Medium (>= 0.2), Low, or Unknown.')
        public String riskBand;
        @InvocableVariable(label='Sanctioned' description='True only for a confirmed sanctions-list match.')
        public Boolean sanctioned;
        @InvocableVariable(label='Explanation' description='The risk drivers behind the score. Quote these; do not add others.')
        public String explanation;
        @InvocableVariable(label='Source' description='Where the answer came from and how fresh it is.')
        public String source;
        @InvocableVariable(label='Message' description='Why nothing was found, or a note such as other suppliers with a similar name.')
        public String message;
    }

    @InvocableMethod(
        label='Get Supplier Risk'
        description='Returns the SupplyGraph risk of one supplier: a score from 0 to 1, its risk band, whether it is sanctioned, and the drivers that explain the score. Use it when the user asks how risky a supplier is, or why.'
        category='Supplier Risk'
    )
    public static List<Result> getRisk(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            results.add(lookup(r == null ? null : r.supplier));
        }
        return results;
    }

    @TestVisible
    private static Result lookup(String supplier) {
        Result res = new Result();
        if (String.isBlank(supplier)) {
            res.message = 'No supplier was given.';
            return res;
        }
        String query = supplier.trim();
        String asLei = query.toUpperCase();
        Boolean isLei = SupplyGraphClient.isValidLei(asLei);

        List<Supplier__c> rows;
        if (isLei) {
            rows = [
                SELECT Name, LEI__c, Risk_Score__c, Risk_Band__c, Sanctioned__c, Top_Risk_Detail__c,
                    Risk_Synced_At__c, Risk_Sync_Error__c
                FROM Supplier__c
                WHERE LEI__c = :asLei
                WITH USER_MODE
                LIMIT 1
            ];
        } else {
            String pattern = '%' + query + '%';
            rows = [
                SELECT Name, LEI__c, Risk_Score__c, Risk_Band__c, Sanctioned__c, Top_Risk_Detail__c,
                    Risk_Synced_At__c, Risk_Sync_Error__c
                FROM Supplier__c
                WHERE Name LIKE :pattern
                WITH USER_MODE
                ORDER BY Risk_Score__c DESC NULLS LAST, Name
                LIMIT :MAX_NAME_MATCHES
            ];
        }

        if (!rows.isEmpty()) {
            Supplier__c chosen = pick(rows, query);
            if (chosen == null) {
                // Several partial matches and none exact: picking one (say the riskiest) answers a
                // question the user may not have asked. "ASML" matches ASML Holding and ASML Hong Kong.
                res.message =
                    'Several suppliers match "' + query + '": ' + describe(rows, null) +
                    '. Ask the user which one they mean.';
                return res;
            }
            fromRecord(res, chosen);
            if (rows.size() > 1) {
                res.message = 'Other suppliers also match "' + query + '": ' + describe(rows, chosen) + '.';
            }
            return res;
        }
        if (isLei) {
            return live(res, asLei);
        }
        res.message =
            'No Salesforce supplier matches "' + query + '". Give its 20-character LEI to look it up in SupplyGraph.';
        return res;
    }

    /** The only match, or the exact (case-insensitive) name match; null when it is ambiguous. */
    @TestVisible
    private static Supplier__c pick(List<Supplier__c> rows, String query) {
        if (rows.size() == 1) {
            return rows[0];
        }
        for (Supplier__c s : rows) {
            if (s.Name.equalsIgnoreCase(query) || s.LEI__c == query.toUpperCase()) {
                return s;
            }
        }
        return null;
    }

    private static String describe(List<Supplier__c> rows, Supplier__c except) {
        List<String> names = new List<String>();
        for (Supplier__c s : rows) {
            if (s != except) {
                names.add(s.Name + ' (' + s.LEI__c + ')');
            }
        }
        return String.join(names, '; ');
    }

    private static void fromRecord(Result res, Supplier__c s) {
        res.found = s.Risk_Score__c != null;
        res.supplierName = s.Name;
        res.lei = s.LEI__c;
        res.riskScore = s.Risk_Score__c;
        res.riskBand = s.Risk_Band__c;
        res.sanctioned = s.Sanctioned__c;
        res.explanation = String.isBlank(s.Top_Risk_Detail__c) ? 'No risk drivers.' : s.Top_Risk_Detail__c;
        res.source =
            'Salesforce supplier record, ' +
            (s.Risk_Synced_At__c == null
                ? 'never synced from SupplyGraph'
                : 'synced from SupplyGraph at ' + s.Risk_Synced_At__c.formatGmt('yyyy-MM-dd HH:mm') + ' UTC');
        if (String.isNotBlank(s.Risk_Sync_Error__c)) {
            res.source += '; the last sync failed: ' + s.Risk_Sync_Error__c;
        }
        if (!res.found) {
            res.message = 'This supplier has no risk score yet.';
        }
    }

    private static Result live(Result res, String lei) {
        try {
            CompanyRisk risk = new SupplyGraphClient().getCompanyRisk(lei);
            res.found = true;
            res.supplierName = risk.name;
            res.lei = risk.lei;
            res.riskScore = risk.score;
            res.riskBand = band(risk.score);
            res.sanctioned = risk.sanctioned;
            res.explanation = risk.explanations.isEmpty() ? 'No risk drivers.' : String.join(risk.explanations, '\n');
            res.source = 'SupplyGraph, live (not a Salesforce supplier)';
        } catch (SupplyGraphClient.SupplyGraphException e) {
            res.lei = lei;
            res.message = 'SupplyGraph lookup failed: ' + e.getMessage();
        }
        return res;
    }

    /** Same thresholds as the Risk_Band__c formula. */
    @TestVisible
    private static String band(Decimal score) {
        if (score == null) {
            return 'Unknown';
        }
        return score >= 0.5 ? 'High' : score >= 0.2 ? 'Medium' : 'Low';
    }
}
