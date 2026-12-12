/**
 * Fake SupplyGraph API for tests. Company bodies mirror real /api/companies responses
 * (trimmed): a sanctioned company, one with inherited risk over an ownership path, and one
 * with no risk. Unknown LEIs get the API's real 404 body.
 */
@IsTest
public class SupplyGraphMock implements HttpCalloutMock {
    public static final String SANCTIONED_LEI = '253400JT3MQWNDKMJE44';
    public static final String INHERITED_LEI = '724500Y6DUVHQD6OXN27';
    public static final String CLEAN_LEI = '549300KB6NK5SBD14S87';
    public static final String UNKNOWN_LEI = '99999999999999999999';

    /** Paths requested, in order, so tests can assert what was (not) called. */
    public List<String> requested = new List<String>();
    /** When set, every request gets this status and body. */
    public Integer forcedStatus;
    public String forcedBody;
    /** When true, the "network" fails like an unreachable host. */
    public Boolean unreachable = false;

    public HttpResponse respond(HttpRequest req) {
        String path = req.getEndpoint().removeStart(SupplyGraphClient.NAMED_CREDENTIAL);
        requested.add(path);
        if (unreachable) {
            throw new CalloutException('Unable to tunnel through proxy');
        }
        if (forcedStatus != null) {
            return reply(forcedStatus, forcedBody);
        }
        if (path.startsWith('/api/search')) {
            return reply(200, searchBody());
        }
        String lei = path.substringAfter('/api/companies/');
        String body = companyBody(lei);
        return body == null
            ? reply(404, '{"detail": "no company with LEI \'' + lei + '\' (not a valid LEI; use search_companies)"}')
            : reply(200, body);
    }

    public static String companyBody(String lei) {
        if (lei == SANCTIONED_LEI) {
            return '{"ref": "lei:' + SANCTIONED_LEI + '", "name": "Rosneft Oil Company", "legal_country": "RU", ' +
                '"hq_country": "RU", "risk": {"score": 1.0, "own": 1.0, "inherited": 0.0, "drivers": [' +
                '{"signal": "POSSIBLE_SANCTION", "detail": "review-queue candidate NK-2ZN (score 0.95)", ' +
                '"value": 0.0855, "hops": 1, "path": ["RN-Kapital", "Rosneft Oil Company"], "relations": ["PARENT_OF"]}, ' +
                '{"signal": "SANCTIONED", "detail": "LEI_IDENTIFIER match to NK-nq68", "value": 1, "hops": 0, ' +
                '"path": ["Rosneft Oil Company"], "relations": []}]}, ' +
                '"sanctions_matches": [{"sanction_ref": "sanction:NK-nq68", "match_method": "LEI_IDENTIFIER", "confidence": 1.0}], ' +
                '"sanctions_candidates": [], "analyst_actions": []}';
        }
        if (lei == INHERITED_LEI) {
            return '{"ref": "lei:' + INHERITED_LEI + '", "name": "ASML Holding N.V.", "legal_country": "NL", ' +
                '"hq_country": null, "risk": {"score": 0.082761, "own": 0.0, "inherited": 0.082761, "drivers": [' +
                '{"signal": "POSSIBLE_SANCTION", "detail": "review-queue candidate NK-Y2F (score 0.92)", ' +
                '"value": 0.0828, "hops": 1, "path": ["ASML HONG KONG LIMITED", "ASML Holding N.V."], ' +
                '"relations": ["PARENT_OF"]}]}, "sanctions_matches": [], "sanctions_candidates": [], "analyst_actions": []}';
        }
        if (lei == CLEAN_LEI) {
            return '{"ref": "lei:' + CLEAN_LEI + '", "name": "Taiwan Semiconductor Manufacturing", ' +
                '"legal_country": "TW", "hq_country": "TW", "risk": {"score": 0, "own": 0, "inherited": 0, "drivers": []}, ' +
                '"sanctions_matches": [], "sanctions_candidates": [], "analyst_actions": []}';
        }
        return null;
    }

    private static String searchBody() {
        return '{"query": "ASML", "matches": [' +
            '{"ref": "lei:' + INHERITED_LEI + '", "name": "ASML Holding N.V.", "country": "NL", "risk_score": 0.082761, "match_score": 100}, ' +
            '{"ref": "lei:988400U1MOSUV7QYXD28", "name": "ASML KOREA CO., LTD.", "country": "KR", "risk_score": 0.066209, "match_score": 99}]}';
    }

    private static HttpResponse reply(Integer status, String body) {
        HttpResponse res = new HttpResponse();
        res.setStatusCode(status);
        res.setHeader('Content-Type', 'application/json');
        res.setBody(body == null ? '' : body);
        return res;
    }

    /** Install a fresh mock and return it. */
    public static SupplyGraphMock install() {
        SupplyGraphMock mock = new SupplyGraphMock();
        Test.setMock(HttpCalloutMock.class, mock);
        return mock;
    }
}
