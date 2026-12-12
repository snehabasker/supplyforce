"""push_datacloud.py with a fake SupplyGraph API and a fake HTTP layer (no network)."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import push_datacloud as pd
from test_export_seed import API, BUYER_A, BUYER_B, SANCTIONED

SCORED_AT = "2026-12-02T16:16:19.785393+01:00"


def fetch(path: str) -> dict:
    if path == "/api/summary":
        return {"scored_at": SCORED_AT}
    if path == "/api/risks?limit=20":
        return API["/api/risks?limit=5"]
    return API[path]


class FakeHttp:
    def __init__(self, *responses):
        self.responses = list(responses)
        self.calls: list[tuple[str, str, dict, bytes | None]] = []

    def __call__(self, method, url, headers, body):
        self.calls.append((method, url, headers, body))
        return self.responses.pop(0)


def test_records_are_typed_and_keyed_on_lei_and_scoring_run() -> None:
    records = pd.build_records(fetch, [BUYER_A, BUYER_B])
    r = {x["lei"]: x for x in records}[SANCTIONED]
    assert r["event_id"] == f"{SANCTIONED}:{SCORED_AT}"
    assert (r["risk_score"], r["sanctioned"], r["top_signal"]) == (1.0, True, "SANCTIONED")
    assert r["scored_at"] == SCORED_AT
    assert len({x["event_id"] for x in records}) == len(records) == 4


def test_blank_strings_become_nulls_not_empty_values() -> None:
    records = {x["lei"]: x for x in pd.build_records(fetch, [BUYER_A, BUYER_B])}
    clean = records["ONLYB00000000000OB22"]
    assert clean["top_signal"] is None and clean["top_detail"] is None
    assert clean["risk_score"] == 0.0 and clean["sanctioned"] is False


def test_missing_scoring_run_is_an_error() -> None:
    with pytest.raises(pd.IngestError, match="no scoring run"):
        pd.build_records(lambda p: {"scored_at": None} if p == "/api/summary" else fetch(p), [BUYER_A])


def test_token_exchange_returns_token_and_https_tenant() -> None:
    http = FakeHttp((200, {"access_token": "dc", "instance_url": "abc.c360a.salesforce.com"}))
    assert pd.data_cloud_token(http, "https://org.my.salesforce.com/", "sf") == \
        ("dc", "https://abc.c360a.salesforce.com")
    method, url, _, body = http.calls[0]
    assert (method, url) == ("POST", "https://org.my.salesforce.com/services/a360/token")
    assert b"subject_token=sf" in body and b"grant-type%3Aexternal%3Acdp" in body


def test_token_exchange_explains_a_missing_scope() -> None:
    http = FakeHttp((400, {"error": "invalid_request", "error_description": "invalid subject token"}))
    with pytest.raises(pd.IngestError, match="cdp_ingest_api"):
        pd.data_cloud_token(http, "https://org", "sf")


def test_push_batches_at_200_and_targets_the_source_object() -> None:
    records = [{"event_id": str(i)} for i in range(450)]
    http = FakeHttp(*[(202, {"accepted": True})] * 3)
    assert pd.push(http, "https://t.c360a.salesforce.com", "dc", "SupplyGraph_x", records) == 450
    assert [len(json.loads(c[3])["data"]) for c in http.calls] == [200, 200, 50]
    assert http.calls[0][1] == "https://t.c360a.salesforce.com/api/v1/ingest/sources/SupplyGraph_x/supplier_risk_score"
    assert http.calls[0][2]["Authorization"] == "Bearer dc"


def test_push_stops_at_the_first_rejected_batch() -> None:
    http = FakeHttp((202, {}), (400, {"error": "schema mismatch"}))
    with pytest.raises(pd.IngestError, match="records 200-399 failed \\(400\\)"):
        pd.push(http, "https://t", "dc", "s", [{"event_id": str(i)} for i in range(450)])
    assert len(http.calls) == 2
