"""Stream SupplyGraph supplier risk scores into Data Cloud through the Ingestion API.

One record per supplier per SupplyGraph scoring run (`event_id` = "<lei>:<scored_at>"), so
re-sending the same run upserts and a new run adds history. Same suppliers and wording as
export_seed.py. Standard library only; the Salesforce token comes from the sf CLI's login.

    python scripts/push_datacloud.py --source SupplyGraph_<id> --base-url http://127.0.0.1:8000
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import export_seed as es

OBJECT = "supplier_risk_score"
BATCH = 200  # streaming ingestion accepts at most 200 records per request
TOKEN_GRANT = "urn:salesforce:grant-type:external:cdp"
SUBJECT_TYPE = "urn:ietf:params:oauth:token-type:access_token"

# (method, url, headers, body bytes) -> (status, parsed json or text)
Http = Callable[[str, str, dict, bytes | None], tuple[int, object]]


class IngestError(RuntimeError):
    pass


def urllib_http(method: str, url: str, headers: dict, body: bytes | None) -> tuple[int, object]:
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            status, raw = res.status, res.read()
    except urllib.error.HTTPError as exc:
        status, raw = exc.code, exc.read()
    text = raw.decode("utf-8", "replace")
    try:
        return status, json.loads(text) if text else {}
    except json.JSONDecodeError:
        return status, text


def _sf_json(*args: str) -> dict:
    """Run an sf CLI command with --json and return its "result"."""
    sf = shutil.which("sf") or shutil.which("sf.cmd")
    if not sf:
        raise IngestError("the Salesforce CLI (sf) is not on PATH")
    out = subprocess.run([sf, *args, "--json"], capture_output=True, text=True, check=False)
    try:
        return json.loads(out.stdout)["result"]
    except (json.JSONDecodeError, KeyError, TypeError) as exc:
        raise IngestError(f"sf {' '.join(args[:2])} failed: {out.stderr.strip()[:300]}") from exc


def sf_login(org: str, run=_sf_json) -> tuple[str, str]:
    """Instance URL and access token of an org the sf CLI is logged in to.

    `sf org display` redacts the token (it prints a "[REDACTED]..." placeholder), so the
    token comes from `sf org auth show-access-token`. Sending the placeholder made the
    Data Cloud exchange fail with "invalid subject token", which looked like a scope problem.
    """
    instance_url = run("org", "display", "-o", org).get("instanceUrl")
    token = run("org", "auth", "show-access-token", "-o", org).get("accessToken") or ""
    if not instance_url or not token or "REDACTED" in token.upper():
        raise IngestError(f"could not get an access token for {org!r} from the sf CLI")
    return instance_url, token


def data_cloud_token(http: Http, instance_url: str, sf_token: str) -> tuple[str, str]:
    """Exchange a Salesforce access token for a Data Cloud token and the tenant endpoint."""
    body = urllib.parse.urlencode({"grant_type": TOKEN_GRANT, "subject_token": sf_token,
                                   "subject_token_type": SUBJECT_TYPE}).encode()
    status, data = http("POST", instance_url.rstrip("/") + "/services/a360/token",
                        {"Content-Type": "application/x-www-form-urlencoded"}, body)
    if status != 200 or not isinstance(data, dict) or "access_token" not in data:
        detail = data.get("error_description") if isinstance(data, dict) else str(data)[:200]
        hint = (" (the login app needs the cdp_ingest_api and cdp_api scopes; log in again after adding them)"
                if detail == "invalid subject token" else "")
        raise IngestError(f"Data Cloud token exchange failed ({status}): {detail}{hint}")
    tenant = data["instance_url"]
    return data["access_token"], tenant if tenant.startswith("http") else "https://" + tenant


def to_record(row: dict, scored_at: str) -> dict:
    """export_seed's supplier row (strings, CSV-shaped) -> a typed Ingestion API record."""
    return {
        "event_id": f"{row['LEI__c']}:{scored_at}",
        "lei": row["LEI__c"],
        "name": row["Name"],
        "country": row["Country__c"] or None,
        "risk_score": float(row["Risk_Score__c"]),
        "own_risk": float(row["Own_Risk__c"]),
        "inherited_risk": float(row["Inherited_Risk__c"]),
        "sanctioned": row["Sanctioned__c"] == "true",
        "top_signal": row["Top_Risk_Signal__c"] or None,
        "top_detail": row["Top_Risk_Detail__c"] or None,
        "scored_at": scored_at,
    }


def build_records(fetch: es.Fetch, buyers: list[str]) -> list[dict]:
    scored_at = fetch("/api/summary")["scored_at"]
    if not scored_at:
        raise IngestError("SupplyGraph has no scoring run (summary.scored_at is empty)")
    _, suppliers = es.export(fetch, buyers, watchlist_min=0.25, watchlist_size=20)
    return [to_record(row, scored_at) for row in suppliers]


def push(http: Http, tenant: str, dc_token: str, source: str, records: list[dict]) -> int:
    url = f"{tenant.rstrip('/')}/api/v1/ingest/sources/{urllib.parse.quote(source)}/{OBJECT}"
    headers = {"Authorization": f"Bearer {dc_token}", "Content-Type": "application/json"}
    for i in range(0, len(records), BATCH):
        status, data = http("POST", url, headers, json.dumps({"data": records[i:i + BATCH]}).encode())
        if status not in (200, 201, 202):
            raise IngestError(f"ingest of records {i}-{i + BATCH - 1} failed ({status}): {str(data)[:300]}")
    return len(records)


SCHEMA_FILE = Path(__file__).resolve().parent.parent / "datacloud" / "supplygraph-ingest-schema.yaml"
DC_TYPES = {("string", None): "Text", ("string", "date-time"): "DateTime", ("number", None): "Number",
            ("boolean", None): "Boolean"}


def schema_fields(yaml_text: str) -> list[dict]:
    """Fields of the committed OpenAPI schema, as Data Cloud schema fields (name, label, dataType).

    A tiny reader for this one file's shape (property name, then type / format lines), so the
    script stays stdlib-only; an unknown type is an error rather than a silent Text.
    """
    fields: list[dict] = []
    in_props, current, ftype, fmt = False, None, None, None

    def flush():
        if current is None:
            return
        if (ftype, fmt) not in DC_TYPES:
            raise IngestError(f"schema field {current!r}: unsupported type {ftype!r} format {fmt!r}")
        fields.append({"name": current, "label": current, "dataType": DC_TYPES[(ftype, fmt)]})

    for line in yaml_text.splitlines():
        stripped, indent = line.strip(), len(line) - len(line.lstrip())
        if stripped == "properties:":
            in_props, prop_indent = True, indent + 2
            continue
        if not in_props or not stripped:
            continue
        if indent == prop_indent and stripped.endswith(":"):
            flush()
            current, ftype, fmt = stripped[:-1], None, None
        elif indent > prop_indent and stripped.startswith("type:"):
            ftype = stripped.split(":", 1)[1].strip()
        elif indent > prop_indent and stripped.startswith("format:"):
            fmt = stripped.split(":", 1)[1].strip()
        elif indent < prop_indent:
            break
    flush()
    if not fields:
        raise IngestError("no properties found in the ingest schema")
    return fields


def upload_schema(http: Http, instance_url: str, sf_token: str, connection_id: str, fields: list[dict]) -> dict:
    """PUT the object schema onto the Ingestion API connection (Connect API; replaces it)."""
    body = {"schemas": [{"schemaType": "IngestApi", "name": OBJECT, "label": OBJECT, "fields": fields}]}
    url = f"{instance_url.rstrip('/')}/services/data/v66.0/ssot/connections/{connection_id}/schema"
    status, data = http("PUT", url, {"Authorization": f"Bearer {sf_token}", "Content-Type": "application/json"},
                        json.dumps(body).encode())
    if status != 200:
        raise IngestError(f"schema upload failed ({status}): {str(data)[:300]}")
    return data


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--source", default="", help="Ingestion API connector API name, e.g. SupplyGraph_<id>")
    p.add_argument("--base-url", default="http://127.0.0.1:8000", help="SupplyGraph API")
    p.add_argument("--org", default="supplyforce-dev", help="sf CLI alias of the org")
    p.add_argument("--dry-run", action="store_true", help="Print the records instead of sending them")
    p.add_argument("--upload-schema", metavar="CONNECTION_ID",
                   help="Only upload datacloud/supplygraph-ingest-schema.yaml to this Ingestion API connection")
    args = p.parse_args(argv)
    try:
        if args.upload_schema:
            instance, sf_token = sf_login(args.org)
            fields = schema_fields(SCHEMA_FILE.read_text(encoding="utf-8"))
            upload_schema(urllib_http, instance, sf_token, args.upload_schema, fields)
            print(f"uploaded {OBJECT} ({len(fields)} fields) to connection {args.upload_schema}")
            return 0
        if not args.source and not args.dry_run:
            p.error("--source is required to send records")
        records = build_records(es.http_fetch(args.base_url), es.DEFAULT_BUYERS)
        if args.dry_run:
            print(json.dumps(records[:3], indent=1, ensure_ascii=False), f"\n... {len(records)} records")
            return 0
        instance, sf_token = sf_login(args.org)
        dc_token, tenant = data_cloud_token(urllib_http, instance, sf_token)
        sent = push(urllib_http, tenant, dc_token, args.source, records)
    except (IngestError, urllib.error.URLError, OSError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(f"sent {sent} {OBJECT} records to {args.source} (scoring run {records[0]['scored_at']})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
