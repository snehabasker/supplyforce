/**
 * A SupplyGraph company's risk, flattened for Salesforce: the scores, whether there is a
 * confirmed sanctions match, the top driver, and one readable line per driver (for the
 * agent and for case descriptions). Every non-zero score comes with at least one driver.
 */
public with sharing class CompanyRisk {
    public static final Integer MAX_EXPLANATIONS = 5;

    public String lei;
    public String name;
    public String country;
    public Decimal score = 0;
    public Decimal ownRisk = 0;
    public Decimal inheritedRisk = 0;
    /** A confirmed sanctions-list match. Review-queue candidates do not count. */
    public Boolean sanctioned = false;
    public String topSignal;
    public String topDetail;
    public List<String> explanations = new List<String>();

    public static CompanyRisk fromCompany(Map<String, Object> company) {
        CompanyRisk r = new CompanyRisk();
        r.lei = leiFromRef((String) company.get('ref'));
        r.name = (String) company.get('name');
        String hq = (String) company.get('hq_country');
        r.country = String.isNotBlank(hq) ? hq : (String) company.get('legal_country');

        Object matches = company.get('sanctions_matches');
        r.sanctioned = matches instanceof List<Object> && !((List<Object>) matches).isEmpty();

        Object riskRaw = company.get('risk');
        if (!(riskRaw instanceof Map<String, Object>)) {
            return r; // no risk row: an unscored company is reported as 0, not guessed
        }
        Map<String, Object> risk = (Map<String, Object>) riskRaw;
        r.score = toDecimal(risk.get('score'));
        r.ownRisk = toDecimal(risk.get('own'));
        r.inheritedRisk = toDecimal(risk.get('inherited'));

        Object driversRaw = risk.get('drivers');
        List<Object> drivers = driversRaw instanceof List<Object> ? (List<Object>) driversRaw : new List<Object>();
        Map<String, Object> top;
        for (Object o : drivers) {
            Map<String, Object> d = (Map<String, Object>) o;
            if (top == null || toDecimal(d.get('value')) > toDecimal(top.get('value'))) {
                top = d;
            }
            if (r.explanations.size() < MAX_EXPLANATIONS) {
                r.explanations.add(describe(d));
            }
        }
        if (top != null) {
            r.topSignal = (String) top.get('signal');
            r.topDetail = describe(top);
        }
        return r;
    }

    /** "SANCTIONED (1.000): LEI_IDENTIFIER match to … — via A → B". */
    @TestVisible
    private static String describe(Map<String, Object> driver) {
        String line =
            driver.get('signal') +
            ' (' +
            toDecimal(driver.get('value')).setScale(3) +
            '): ' +
            (String) driver.get('detail');
        Object hops = driver.get('hops');
        Object path = driver.get('path');
        if (hops != null && toDecimal(hops) > 0 && path instanceof List<Object>) {
            List<String> names = new List<String>();
            for (Object p : (List<Object>) path) {
                names.add(String.valueOf(p));
            }
            line += ' — via ' + String.join(names, ' → ');
        }
        return line;
    }

    public static String leiFromRef(String ref) {
        return ref != null && ref.startsWith('lei:') ? ref.substringAfter('lei:') : ref;
    }

    /** JSON numbers arrive as Integer, Long, Double or Decimal; normalise, rounded to 3 places. */
    public static Decimal toDecimal(Object o) {
        Decimal d;
        if (o == null) {
            d = 0;
        } else if (o instanceof Decimal) {
            d = (Decimal) o;
        } else if (o instanceof Integer) {
            d = (Integer) o;
        } else if (o instanceof Long) {
            d = (Long) o;
        } else if (o instanceof Double) {
            d = Decimal.valueOf((Double) o);
        } else {
            d = Decimal.valueOf(String.valueOf(o)); // throws TypeException on non-numbers
        }
        return d.setScale(3, System.RoundingMode.HALF_UP);
    }
}
