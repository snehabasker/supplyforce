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


def fake_sf(display_token: str, real_token: str | None):
    calls = []

    def run(*args):
        calls.append(args)
        if args[:2] == ("org", "display"):
            return {"instanceUrl": "https://x.my.salesforce.com", "accessToken": display_token}
        if args[:3] == ("org", "auth", "show-access-token"):
            return {"accessToken": real_token} if real_token else {}
        raise AssertionError(args)

    return run, calls


def test_sf_login_takes_the_token_from_show_access_token_not_org_display():
    # Regression: `sf org display` redacts the token; sending the placeholder made the
    # Data Cloud exchange fail with "invalid subject token".
    run, calls = fake_sf("[REDACTED - use org auth show-access-token]", "00Dxx!real")
    assert pd.sf_login("dev", run=run) == ("https://x.my.salesforce.com", "00Dxx!real")
    assert ("org", "auth", "show-access-token", "-o", "dev") in calls


@pytest.mark.parametrize("real", [None, "[REDACTED]"])
def test_sf_login_refuses_a_missing_or_redacted_token(real):
    run, _ = fake_sf("[REDACTED]", real)
    with pytest.raises(pd.IngestError, match="could not get an access token"):
        pd.sf_login("dev", run=run)


def test_schema_fields_read_the_committed_schema():
    fields = pd.schema_fields(pd.SCHEMA_FILE.read_text(encoding="utf-8"))
    types = {f["name"]: f["dataType"] for f in fields}
    assert next(iter(types)) == "event_id" and len(types) == 11
    assert types["risk_score"] == "Number" and types["sanctioned"] == "Boolean"
    assert types["scored_at"] == "DateTime" and types["lei"] == "Text"


def test_schema_fields_reject_an_unknown_type():
    yaml_text = "components:\n  schemas:\n    x:\n      properties:\n        when:\n          type: integer\n"
    with pytest.raises(pd.IngestError, match="unsupported type 'integer'"):
        pd.schema_fields(yaml_text)


def test_upload_schema_puts_the_ingestapi_shape_the_connect_api_accepts():
    # Shape found against the live org: schemaType IngestApi, label = object name, no isPrimaryKey.
    http = FakeHttp((200, {"schemas": []}))
    pd.upload_schema(http, "https://x.my.salesforce.com/", "tok", "1WMxx", [{"name": "lei", "label": "lei",
                                                                              "dataType": "Text"}])
    method, url, _headers, body = http.calls[0]
    assert method == "PUT" and url.endswith("/services/data/v66.0/ssot/connections/1WMxx/schema")
    schema = json.loads(body)["schemas"][0]
    assert schema["schemaType"] == "IngestApi" and schema["label"] == schema["name"] == "supplier_risk_score"
    assert "isPrimaryKey" not in json.dumps(schema)


def test_upload_schema_failure_is_an_error():
    with pytest.raises(pd.IngestError, match=r"schema upload failed \(400\)"):
        pd.upload_schema(FakeHttp((400, [{"errorCode": "INVALID_API_INPUT"}])), "https://x", "t", "c", [])
