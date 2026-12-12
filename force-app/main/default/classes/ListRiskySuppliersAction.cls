/**
 * Agentforce / Flow action: suppliers above a risk threshold, highest risk first,
 * optionally only those of one customer account or only sanctioned ones.
 */
public with sharing class ListRiskySuppliersAction {
    public static final Decimal DEFAULT_MIN_SCORE = 0.5;
    public static final Integer DEFAULT_MAX_RESULTS = 10;
    public static final Integer MAX_RESULTS_CAP = 50;

    public class Request {
        @InvocableVariable(
            label='Buyer account'
            description='Name (or part of the name) of the customer account whose suppliers to list. Leave empty for all suppliers.'
        )
        public String buyerAccount;
        @InvocableVariable(
            label='Minimum risk score'
            description='Only suppliers with a risk score at or above this, from 0 to 1. Defaults to 0.5, or 0 when listing sanctioned suppliers.'
        )
        public Decimal minRiskScore;
        @InvocableVariable(label='Sanctioned only' description='True to list only suppliers with a confirmed sanctions match.')
        public Boolean sanctionedOnly;
        @InvocableVariable(label='Maximum results' description='How many suppliers to return, 1 to 50. Defaults to 10.')
        public Integer maxResults;
    }

    public class Result {
        @InvocableVariable(label='Total matching' description='How many suppliers match, which can be more than are returned.')
        public Integer totalMatching;
        @InvocableVariable(label='Summary' description='One line per supplier: name, LEI, score, band, sanctioned, top risk driver.')
        public String summary;
        @InvocableVariable(label='Suppliers' description='The matching supplier records, highest risk first.')
        public List<Supplier__c> suppliers;
    }

    @InvocableMethod(
        label='List Risky Suppliers'
        description='Lists suppliers whose SupplyGraph risk score is at or above a threshold, highest first, optionally only one customer account\'s suppliers or only sanctioned ones. Use it for questions like "which of our suppliers are sanctioned?" or "what are ACME\'s riskiest suppliers?".'
        category='Supplier Risk'
    )
    public static List<Result> listRisky(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            results.add(run(r == null ? new Request() : r));
        }
        return results;
    }

    @TestVisible
    private static Result run(Request r) {
        Boolean sanctionedOnly = r.sanctionedOnly == true;
        Decimal minScore = r.minRiskScore != null ? r.minRiskScore : sanctionedOnly ? 0.0 : DEFAULT_MIN_SCORE;
        Integer maxResults = r.maxResults == null
            ? DEFAULT_MAX_RESULTS
            : Math.max(1, Math.min(r.maxResults, MAX_RESULTS_CAP));

        List<String> filters = new List<String>{ 'Risk_Score__c >= :minScore' };
        Map<String, Object> binds = new Map<String, Object>{ 'minScore' => minScore, 'maxResults' => maxResults };
        if (sanctionedOnly) {
            filters.add('Sanctioned__c = true');
        }
        if (String.isNotBlank(r.buyerAccount)) {
            filters.add('Buyer__r.Name LIKE :buyer');
            binds.put('buyer', '%' + r.buyerAccount.trim() + '%');
        }
        String whereClause = ' FROM Supplier__c WHERE ' + String.join(filters, ' AND ');

        Result res = new Result();
        res.totalMatching = Database.countQueryWithBinds('SELECT COUNT()' + whereClause, binds, AccessLevel.USER_MODE);
        res.suppliers = Database.queryWithBinds(
            'SELECT Id, Name, LEI__c, Country__c, Buyer__r.Name, Risk_Score__c, Risk_Band__c, Sanctioned__c,' +
                ' Top_Risk_Signal__c, Top_Risk_Detail__c, Risk_Sync_Error__c' +
                whereClause +
                ' ORDER BY Risk_Score__c DESC, Name LIMIT :maxResults',
            binds,
            AccessLevel.USER_MODE
        );
        res.summary = summarize(res, minScore, sanctionedOnly, r.buyerAccount);
        return res;
    }

    private static String summarize(Result res, Decimal minScore, Boolean sanctionedOnly, String buyer) {
        String scope =
            (sanctionedOnly ? 'sanctioned suppliers' : 'suppliers') +
            ' with risk >= ' + minScore +
            (String.isBlank(buyer) ? '' : ' for accounts matching "' + buyer.trim() + '"');
        if (res.suppliers.isEmpty()) {
            return 'No ' + scope + '.';
        }
        List<String> lines = new List<String>{
            res.totalMatching + ' ' + scope + (res.totalMatching > res.suppliers.size()
                ? '; showing the top ' + res.suppliers.size() + ':'
                : ':')
        };
        for (Supplier__c s : res.suppliers) {
            lines.add(
                '- ' + s.Name + ' (' + s.LEI__c + ')' +
                (s.Buyer__r == null ? '' : ', supplier of ' + s.Buyer__r.Name) +
                ': risk ' + s.Risk_Score__c + ' (' + s.Risk_Band__c + ')' +
                (s.Sanctioned__c ? ', SANCTIONED' : '') +
                (String.isBlank(s.Top_Risk_Detail__c) ? '' : '; top driver: ' + s.Top_Risk_Detail__c) +
                (String.isBlank(s.Risk_Sync_Error__c) ? '' : ' [last sync failed; score may be out of date]')
            );
        }
        return String.join(lines, '\n');
    }
}
