"""Export buyer accounts and their suppliers from a running SupplyGraph API as two CSVs
that `sf data upsert bulk` loads idempotently (both keyed on LEI__c).

Buyers are the companies with supply links in SupplyGraph; each supplier comes with its
risk exactly as SupplyGraph scored it. Companies above --watchlist-min risk that no buyer
links to go under a "SupplyGraph Watchlist" account, so the escalation flow and the agent
have real high-risk rows to act on.

A Supplier__c has one buyer (LEI__c is unique): a supplier of several buyers is kept under
the first buyer listed. Standard library only.

    python scripts/export_seed.py --base-url http://127.0.0.1:8000 --out data
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path

DEFAULT_BUYERS = [
    "549300S4KLFTLO7GSQ80",  # NVIDIA
    "R2I72C950HOYXII45366",  # AMD
    "549300WV6GIDOZJTV909",  # Broadcom
    "KNX4USFCNGPY45LOCE31",  # Intel
    "724500Y6DUVHQD6OXN27",  # ASML
    "H1J8DDZKZP6H7RWC0H53",  # Qualcomm
    "549300MKFYEKVRWML317",  # Unilever
]
WATCHLIST_NAME = "SupplyGraph Watchlist"
NAME_MAX, SIGNAL_MAX, DETAIL_MAX = 80, 40, 255
ACCOUNT_COLUMNS = ["LEI__c", "Name", "AccountNumber", "Description"]
SUPPLIER_COLUMNS = [
    "LEI__c", "Name", "Country__c", "Buyer__r.LEI__c", "Risk_Score__c", "Own_Risk__c",
    "Inherited_Risk__c", "Sanctioned__c", "Top_Risk_Signal__c", "Top_Risk_Detail__c",
    "Risk_Synced_At__c",
]

Fetch = Callable[[str], dict]


def http_fetch(base_url: str) -> Fetch:
    def fetch(path: str) -> dict:
        with urllib.request.urlopen(base_url.rstrip("/") + path, timeout=30) as res:
            return json.load(res)
    return fetch


def lei_of(ref: str) -> str:
    return ref.removeprefix("lei:")


def display_name(company: dict) -> str:
    """Prefer a Latin-script name (users and the agent search in English), else the legal name."""
    legal = company.get("name") or lei_of(company["ref"])
    others = [n.strip() for n in (company.get("other_names") or "").split(";") if n.strip()]
    for name in [legal, *others]:
        if name.isascii():
            return name[:NAME_MAX]
    return legal[:NAME_MAX]


def describe(driver: dict) -> str:
    """Same wording as CompanyRisk.describe in Apex, so seeded and synced rows read alike."""
    line = f"{driver['signal']} ({float(driver.get('value') or 0):.3f}): {driver.get('detail', '')}"
    if (driver.get("hops") or 0) > 0 and driver.get("path"):
        line += " — via " + " → ".join(str(p) for p in driver["path"])
    return line


def supplier_row(company: dict, buyer_lei: str, synced_at: str) -> dict:
    risk = company.get("risk") or {}
    drivers = risk.get("drivers") or []
    top = max(drivers, key=lambda d: float(d.get("value") or 0), default=None)
    return {
        "LEI__c": lei_of(company["ref"]),
        "Name": display_name(company),
        "Country__c": company.get("hq_country") or company.get("legal_country") or "",
        "Buyer__r.LEI__c": buyer_lei,
        "Risk_Score__c": f"{float(risk.get('score') or 0):.3f}",
        "Own_Risk__c": f"{float(risk.get('own') or 0):.3f}",
        "Inherited_Risk__c": f"{float(risk.get('inherited') or 0):.3f}",
        "Sanctioned__c": "true" if company.get("sanctions_matches") else "false",
        "Top_Risk_Signal__c": top["signal"][:SIGNAL_MAX] if top else "",
        "Top_Risk_Detail__c": describe(top)[:DETAIL_MAX] if top else "",
        "Risk_Synced_At__c": synced_at,
    }


def export(fetch: Fetch, buyers: list[str], watchlist_min: float, watchlist_size: int,
           now: datetime | None = None) -> tuple[list[dict], list[dict]]:
    synced_at = (now or datetime.now(UTC)).strftime("%Y-%m-%dT%H:%M:%SZ")
    accounts: list[dict] = []
    suppliers: dict[str, dict] = {}

    for buyer in buyers:
        company = fetch(f"/api/companies/{buyer}")
        accounts.append({"LEI__c": buyer, "Name": display_name(company), "AccountNumber": buyer,
                         "Description": "Buyer exported from SupplyGraph."})
        rel = fetch(f"/api/companies/{buyer}/relationships/suppliers?limit=100")
        for item in rel["items"]:
            lei = lei_of(item["ref"])
            if lei not in suppliers:  # first buyer wins (one buyer per supplier)
                suppliers[lei] = supplier_row(fetch(f"/api/companies/{lei}"), buyer, synced_at)

    risks = fetch(f"/api/risks?limit={watchlist_size}")["companies"]
    watch = [c for c in risks if c["risk_score"] >= watchlist_min and lei_of(c["ref"]) not in suppliers]
    if watch:
        # Not a company: a holder account for high-risk companies no buyer links to. Its
        # LEI__c is a fixed synthetic key (LEI format, never a real LEI) for idempotent upserts.
        accounts.append({"LEI__c": "SUPPLYGRAPHWATCHLS00", "Name": WATCHLIST_NAME, "AccountNumber": "",
                         "Description": f"High-risk companies (score >= {watchlist_min}) exported from "
                                        "SupplyGraph that no buyer links to. Not a real customer."})
        for c in watch:
            lei = lei_of(c["ref"])
            suppliers[lei] = supplier_row(fetch(f"/api/companies/{lei}"), "SUPPLYGRAPHWATCHLS00", synced_at)
    return accounts, list(suppliers.values())


def write_csv(path: Path, columns: list[str], rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=columns, lineterminator="\n")
        w.writeheader()
        w.writerows(rows)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--base-url", default="http://127.0.0.1:8000")
    p.add_argument("--out", type=Path, default=Path("data"))
    p.add_argument("--buyer", action="append", help="Buyer LEI (repeatable). Default: 7 buyers.")
    p.add_argument("--watchlist-min", type=float, default=0.25)
    p.add_argument("--watchlist-size", type=int, default=20)
    args = p.parse_args(argv)
    try:
        accounts, suppliers = export(http_fetch(args.base_url), args.buyer or DEFAULT_BUYERS,
                                     args.watchlist_min, args.watchlist_size)
    except (urllib.error.URLError, OSError) as exc:
        print(f"SupplyGraph API not reachable at {args.base_url}: {exc}", file=sys.stderr)
        return 1
    write_csv(args.out / "accounts.csv", ACCOUNT_COLUMNS, accounts)
    write_csv(args.out / "suppliers.csv", SUPPLIER_COLUMNS, suppliers)
    high = sum(float(s["Risk_Score__c"]) >= 0.5 for s in suppliers)
    sanctioned = sum(s["Sanctioned__c"] == "true" for s in suppliers)
    print(f"{len(accounts)} accounts, {len(suppliers)} suppliers "
          f"({high} with risk >= 0.5, {sanctioned} sanctioned) -> {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
