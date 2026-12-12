# Data Cloud: SupplyGraph risk scores via the Ingestion API

Goal: every SupplyGraph scoring run lands in Data Cloud as `supplier_risk_score` rows keyed on
`event_id = "<lei>:<scored_at>"`, so Data Cloud keeps the risk *history* that the CRM record
(`Supplier__c`, latest score only) does not.

## What is live (org `supplyforce-dev`)

| Piece | State | How |
|---|---|---|
| Ingestion API connection `SupplyGraph` | CONNECTED (id `1WMak000000Qh69GAC`) | Connect API `POST /ssot/connections` |
| Object schema `supplier_risk_score` (11 fields) | Available | `python scripts/push_datacloud.py --upload-schema 1WMak000000Qh69GAC` |
| Data Cloud token exchange | works | `scripts/push_datacloud.py` (`/services/a360/token`) |
| Data stream on the schema | **missing** | see below |
| `Data_Cloud_Supplier_Extract` permission set | assigned to the Platform Integration User | lets the CRM connector read `Supplier__c` (for a CRM stream later) |

Until a data stream exists, the ingest endpoint
`/api/v1/ingest/sources/<connection>/supplier_risk_score` returns 404.

## What was learned the hard way

- **`sf org display --json` redacts the access token** (CLI 2.16x prints a `[REDACTED…]`
  placeholder; `--verbose` does not help for JWT logins). Sending the placeholder produced
  `invalid subject token` from the token exchange and `INVALID_AUTH_HEADER` from the Connect API,
  which looked like missing OAuth scopes. The real token comes from
  `sf org auth show-access-token`. `sf_login` uses it; a regression test pins this.
  Also, `sf api request rest` returned NOT_FOUND even for `/limits`, so earlier "this endpoint is
  UI-only" conclusions drawn through it were wrong.
- Schema upload is `PUT /ssot/connections/{id}/schema` (POST and PATCH are not allowed). Accepted shape:
  `schemaType: "IngestApi"`, `label` equal to `name` (the label is validated as the object name: no
  spaces), fields `{name, label, dataType}`, no `isPrimaryKey`.
- `POST /ssot/data-streams` parses an IngestApi body (`connectorInfo.connectorDetails = {name, events}`,
  `dataLakeObjectInfo = {name, label, category, recordModifiedFieldName, fields[]}`, `sourceFields[]`,
  `refreshConfig`) but answers `Illegal argument for data stream creation: <name>` for every name,
  category and minimal variant tried. The cause is not known yet.
- Deploying `DataStreamDefinition` / `MktDataTranObject` / `DataSourceObject` / `__dll` metadata
  (copied from the org's own `Account_Home` stream) succeeds but creates no data stream: those
  types package a stream definition; they do not activate one. They were deleted again so they
  cannot clash with the stream wizard.

## The one remaining step

Create the data stream once in Data Cloud (Data Streams → New → Ingestion API → `SupplyGraph` →
object `supplier_risk_score`, category Engagement, primary key `event_id`, event time `scored_at`).
Then:

```
supplygraph serve --port 8765            # in the supplygraph repo
python scripts/push_datacloud.py --source SupplyGraph_7841b999_cd69_44ac_8613_e3d3cd09b472 --base-url http://127.0.0.1:8765
```
