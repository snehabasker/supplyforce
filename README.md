# supplyforce

Supplier risk from [supplygraph](https://github.com/snehabasker/supplygraph) inside Salesforce:
Apex keeps `Supplier__c` records in sync with SupplyGraph's explained risk scores, a
record-triggered Flow opens a Case when a supplier becomes high-risk, and two invocable
actions let an Agentforce agent answer "which of our suppliers are sanctioned?" with the
reason behind each score.

```
SupplyGraph API ──(Named Credential, Apex callout)──► SupplierRiskSync (Queueable)
                                                          │ writes risk fields
   SupplierTrigger (LEI new/changed) ──enqueues──┘        ▼
                                                     Supplier__c ──► Supplier_Risk_Escalation (Flow) ──► Case
                                                          ▲
   Agentforce agent ──► GetSupplierRiskAction / ListRiskySuppliersAction (@InvocableMethod)
```

## Status

| Piece | State |
|---|---|
| `Supplier__c` object, LEI validation, Risk Band formula, history tracking | Deployed to a Developer Edition org |
| Apex callout client, risk sync job, trigger | Deployed; all 51 Apex test methods pass, 98% coverage |
| Supplier Risk Escalation Flow | Deployed; 8 Apex tests drive it through real DML |
| Agentforce agent (Agent Script, 2 Apex actions, dedicated read-only agent user) | Published and active (v4); agent tests 27/27 and 24/27; 0 of 24 single-supplier lookups skipped. Open: list questions sometimes get a preamble instead of an action call. See [docs/agent.md](docs/agent.md) |
| Real data | 8 accounts and 23 suppliers exported from the SupplyGraph warehouse; the Flow opened 3 Cases |
| Live sync against SupplyGraph | Not yet: the Named Credential points at a placeholder until the API is reachable from Salesforce, so every sync records `Risk_Sync_Error__c` (the values from the export are kept) |
| Data Cloud ingestion | In progress: Ingestion API connector created (via the API), schema in `datacloud/`, pusher `scripts/push_datacloud.py` tested offline. Blocked: the login app's token is refused by Data Cloud's token exchange ("invalid subject token") although `cdp_ingest_api`/`cdp_api` are granted; schema upload and data-stream creation are UI-only in this org |

## Design choices

- **Failures are visible, never silent.** A failed lookup keeps the last good score and writes the
  reason to `Risk_Sync_Error__c`; the agent action reports it in its `source` field and never
  invents a score (an unscored supplier is "not found", not 0).
- **Only the sync writes risk.** Risk fields are read-only in the `Supplier_Risk_Manager`
  permission set; `SupplierRiskSync` writes them in system mode. User-facing queries run in user mode.
- **No callout limits surprises.** All callouts happen before any DML, at most 50 per job; the rest
  is chained into a new job.
- **One case per episode.** The Flow fires only when the score *crosses* 0.5 and skips suppliers that
  already have an open risk case, so a score that dips and recovers does not open a duplicate.
- **Idempotent loads.** Accounts and suppliers are upserted on `LEI__c`; reloading changes nothing.
- **Known limit:** a supplier has one buyer (`LEI__c` is unique). A junction object would model
  suppliers shared by several buyers.

## Commands

```powershell
# Deploy and test (org alias supplyforce-dev; see docs/setup.md for the JWT login)
sf project deploy start --source-dir force-app --target-org supplyforce-dev
sf org assign permset --name Supplier_Risk_Manager --target-org supplyforce-dev
sf apex run test --test-level RunLocalTests --code-coverage --result-format human --wait 20 --target-org supplyforce-dev

# Export real data from a running SupplyGraph API, then load it (idempotent)
python scripts/export_seed.py --base-url http://127.0.0.1:8000 --out data
sf data upsert bulk --sobject Account --file data/accounts.csv --external-id LEI__c --line-ending LF --wait 10
sf data upsert bulk --sobject Supplier__c --file data/suppliers.csv --external-id LEI__c --line-ending LF --wait 10

# Python checks (export script)
python -m pytest
python -m ruff check .
```
