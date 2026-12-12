/**
 * Read-only client for the SupplyGraph Explorer API.
 *
 * Every call goes through the SupplyGraph_API named credential, so the base URL (and a token,
 * if the API ever needs one) lives in Setup rather than in code. Any failure — unreachable,
 * non-200, malformed body — surfaces as a SupplyGraphException with the HTTP status when
 * there is one; callers decide whether to record it, never to swallow it.
 */
public with sharing class SupplyGraphClient {
    public static final String NAMED_CREDENTIAL = 'callout:SupplyGraph_API';
    @TestVisible
    private static final Integer TIMEOUT_MS = 20000;
    private static final Pattern LEI_PATTERN = Pattern.compile('[A-Z0-9]{18}[0-9]{2}');

    public class SupplyGraphException extends Exception {
        /** HTTP status, or null when no response came back (bad input, unreachable host). */
        public Integer statusCode;

        /** 404 means "no such company": retrying will not help. 5xx / no response may. */
        public Boolean isNotFound() {
            return statusCode == 404;
        }
    }

    /** One search hit: enough to pick an LEI. */
    public class CompanyMatch {
        public String lei;
        public String name;
        public String country;
        public Decimal riskScore;
    }

    public static Boolean isValidLei(String lei) {
        return String.isNotBlank(lei) && LEI_PATTERN.matcher(lei).matches();
    }

    /** GET /api/companies/{lei}: the company with its risk score and explained drivers. */
    public CompanyRisk getCompanyRisk(String lei) {
        if (!isValidLei(lei)) {
            throw failure('Not a valid LEI: ' + lei, null);
        }
        Object body = getJson('/api/companies/' + lei);
        if (!(body instanceof Map<String, Object>)) {
            throw failure('SupplyGraph returned an unexpected body for ' + lei, 200);
        }
        return CompanyRisk.fromCompany((Map<String, Object>) body);
    }

    /** GET /api/search: fuzzy name / LEI search, best match first. */
    public List<CompanyMatch> search(String query, Integer limitCount) {
        if (String.isBlank(query)) {
            throw failure('Search query is empty', null);
        }
        Integer bounded = Math.max(1, Math.min(limitCount == null ? 5 : limitCount, 20));
        Object body = getJson(
            '/api/search?q=' + EncodingUtil.urlEncode(query.trim(), 'UTF-8') + '&limit=' + bounded
        );
        List<CompanyMatch> matches = new List<CompanyMatch>();
        Object raw = body instanceof Map<String, Object> ? ((Map<String, Object>) body).get('matches') : null;
        if (!(raw instanceof List<Object>)) {
            throw failure('SupplyGraph search returned no "matches" list', 200);
        }
        for (Object o : (List<Object>) raw) {
            Map<String, Object> m = (Map<String, Object>) o;
            CompanyMatch match = new CompanyMatch();
            match.lei = CompanyRisk.leiFromRef((String) m.get('ref'));
            match.name = (String) m.get('name');
            match.country = (String) m.get('country');
            match.riskScore = CompanyRisk.toDecimal(m.get('risk_score'));
            matches.add(match);
        }
        return matches;
    }

    private Object getJson(String path) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + path);
        req.setMethod('GET');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(TIMEOUT_MS);
        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (CalloutException e) {
            throw failure('SupplyGraph unreachable: ' + e.getMessage(), null);
        }
        Integer status = res.getStatusCode();
        if (status != 200) {
            throw failure('SupplyGraph returned ' + status + ' for ' + path + ': ' + detail(res.getBody()), status);
        }
        try {
            return JSON.deserializeUntyped(res.getBody());
        } catch (JSONException e) {
            throw failure('SupplyGraph returned malformed JSON for ' + path, status);
        }
    }

    /** FastAPI puts the reason in {"detail": "..."}; fall back to the start of the body. */
    @TestVisible
    private static String detail(String body) {
        if (String.isBlank(body)) {
            return '(empty body)';
        }
        try {
            Object parsed = JSON.deserializeUntyped(body);
            if (parsed instanceof Map<String, Object>) {
                Object d = ((Map<String, Object>) parsed).get('detail');
                if (d instanceof String) {
                    return (String) d;
                }
            }
        } catch (JSONException e) {
            // Not JSON (e.g. a proxy's HTML error page): report the raw start below.
            System.debug(LoggingLevel.FINE, 'Non-JSON error body: ' + e.getMessage());
        }
        return body.abbreviate(200);
    }

    private static SupplyGraphException failure(String message, Integer status) {
        SupplyGraphException e = new SupplyGraphException(message);
        e.statusCode = status;
        return e;
    }
}
