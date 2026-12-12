"""export_seed.py on a fake SupplyGraph API (no network)."""

from __future__ import annotations

import csv
import sys
import urllib.error
from datetime import UTC, datetime
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import export_seed as es

BUYER_A, BUYER_B = "BUYERA00000000000A01", "BUYERB00000000000B02"
SHARED, ONLY_B, SANCTIONED, CHINESE = ("SHARED0000000000SH11", "ONLYB00000000000OB22",
                                      "SANCT00000000000SC33", "CHINA00000000000CN44")


def company(lei, name, score=0.0, drivers=(), sanctioned=False, other_names=None, hq="US"):
    return {"ref": f"lei:{lei}", "name": name, "other_names": other_names, "hq_country": hq,
            "legal_country": "XX", "risk": {"score": score, "own": score, "inherited": 0.0,
                                            "drivers": list(drivers)},
            "sanctions_matches": [{"sanction_ref": "s"}] if sanctioned else []}


API = {
    f"/api/companies/{BUYER_A}": company(BUYER_A, "Buyer A Inc"),
    f"/api/companies/{BUYER_B}": company(BUYER_B, "Buyer B Inc"),
    f"/api/companies/{BUYER_A}/relationships/suppliers?limit=100": {"items": [{"ref": f"lei:{SHARED}"},
                                                                              {"ref": f"lei:{CHINESE}"}]},
    f"/api/companies/{BUYER_B}/relationships/suppliers?limit=100": {"items": [{"ref": f"lei:{SHARED}"},
                                                                              {"ref": f"lei:{ONLY_B}"}]},
    f"/api/companies/{SHARED}": company(SHARED, "Shared Supplier", 0.08, [
        {"signal": "POSSIBLE_SANCTION", "detail": "candidate", "value": 0.0828, "hops": 1,
         "path": ["Sub HK", "Shared Supplier"]}]),
    f"/api/companies/{ONLY_B}": company(ONLY_B, "Only B", hq=None),
    f"/api/companies/{CHINESE}": company(CHINESE, "台灣積體電路製造股份有限公司",
                                         other_names="台積電;Taiwan Semiconductor Manufacturing Company Limited"),
    f"/api/companies/{SANCTIONED}": company(SANCTIONED, "Sanctioned Co", 1.0, [
        {"signal": "SANCTIONED", "detail": "LEI match", "value": 1.0, "hops": 0, "path": ["Sanctioned Co"]},
        {"signal": "DISRUPTION", "detail": "fire", "value": 0.2, "hops": 0}], sanctioned=True),
    "/api/risks?limit=5": {"companies": [
        {"ref": f"lei:{SANCTIONED}", "risk_score": 1.0},
        {"ref": f"lei:{SHARED}", "risk_score": 0.3},    # already a supplier: not duplicated
        {"ref": "lei:LOWRISK0000000000LR55", "risk_score": 0.1}]},  # below the threshold
}
NOW = datetime(2026, 12, 12, 9, 0, tzinfo=UTC)


def fake_fetch(path: str) -> dict:
    return API[path]


def run():
    return es.export(fake_fetch, [BUYER_A, BUYER_B], watchlist_min=0.25, watchlist_size=5, now=NOW)


def test_shared_supplier_is_kept_once_under_the_first_buyer() -> None:
    _, suppliers = run()
    by_lei = {s["LEI__c"]: s for s in suppliers}
    assert len(suppliers) == len(by_lei) == 4
    assert by_lei[SHARED]["Buyer__r.LEI__c"] == BUYER_A
    assert by_lei[ONLY_B]["Buyer__r.LEI__c"] == BUYER_B


def test_watchlist_holds_high_risk_companies_no_buyer_links_to() -> None:
    accounts, suppliers = run()
    assert [a["Name"] for a in accounts] == ["Buyer A Inc", "Buyer B Inc", es.WATCHLIST_NAME]
    watch = [s for s in suppliers if s["Buyer__r.LEI__c"] == "SUPPLYGRAPHWATCHLS00"]
    assert [s["LEI__c"] for s in watch] == [SANCTIONED]


def test_risk_fields_match_the_apex_wording() -> None:
    _, suppliers = run()
    by_lei = {s["LEI__c"]: s for s in suppliers}
    s = by_lei[SANCTIONED]
    assert (s["Risk_Score__c"], s["Sanctioned__c"], s["Top_Risk_Signal__c"]) == ("1.000", "true", "SANCTIONED")
    assert s["Top_Risk_Detail__c"] == "SANCTIONED (1.000): LEI match"
    assert by_lei[SHARED]["Top_Risk_Detail__c"] == \
        "POSSIBLE_SANCTION (0.083): candidate — via Sub HK → Shared Supplier"
    assert s["Risk_Synced_At__c"] == "2026-12-12T09:00:00Z"


def test_zero_risk_company_has_blank_driver_and_falls_back_to_legal_country() -> None:
    _, suppliers = run()
    s = {r["LEI__c"]: r for r in suppliers}[ONLY_B]
    assert (s["Risk_Score__c"], s["Top_Risk_Signal__c"], s["Top_Risk_Detail__c"]) == ("0.000", "", "")
    assert s["Country__c"] == "XX"


def test_display_name_prefers_a_latin_alias_and_truncates() -> None:
    _, suppliers = run()
    assert {r["LEI__c"]: r for r in suppliers}[CHINESE]["Name"] == \
        "Taiwan Semiconductor Manufacturing Company Limited"
    assert es.display_name({"ref": "lei:X", "name": "株式会社", "other_names": None}) == "株式会社"
    assert len(es.display_name({"ref": "lei:X", "name": "N" * 200})) == es.NAME_MAX


def test_csvs_round_trip_with_unicode(tmp_path: Path) -> None:
    _, suppliers = run()
    es.write_csv(tmp_path / "suppliers.csv", es.SUPPLIER_COLUMNS, suppliers)
    with (tmp_path / "suppliers.csv").open(encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    assert rows == suppliers
    assert "→" in (tmp_path / "suppliers.csv").read_text(encoding="utf-8")


def test_unreachable_api_exits_1_without_writing(tmp_path: Path, monkeypatch, capsys) -> None:
    def down(_base):
        def fetch(_path):
            raise urllib.error.URLError("connection refused")
        return fetch
    monkeypatch.setattr(es, "http_fetch", down)
    assert es.main(["--out", str(tmp_path)]) == 1
    assert "not reachable" in capsys.readouterr().err
    assert not (tmp_path / "accounts.csv").exists()


@pytest.mark.parametrize("value,expected", [(None, "0.000"), (0.0004, "0.000"), (0.0005, "0.001")])
def test_scores_are_rounded_to_three_places(value, expected) -> None:
    row = es.supplier_row({"ref": "lei:X", "risk": {"score": value}}, "B", "t")
    assert row["Risk_Score__c"] == expected
