# Supplier Risk Agent

An Agentforce service agent defined as code in Agent Script
(`force-app/main/default/aiAuthoringBundles/Supplier_Risk_Agent/Supplier_Risk_Agent.agent`).
It routes supplier questions to a `supplier_risk` subagent with two Apex actions:

| Action | Apex | Use |
|---|---|---|
| `get_supplier_risk` | `GetSupplierRiskAction` | One supplier by name or LEI: score, band, sanctioned, explanation, source |
| `list_risky_suppliers` | `ListRiskySuppliersAction` | Suppliers above a threshold, optionally one buyer account or sanctioned only |

It runs as a dedicated agent user (`Einstein Agent User` profile) whose only grants come from the
`Supplier_Risk_Agent` permission set: read-only on suppliers and accounts, the two action classes, and
the SupplyGraph named-credential principal. `AgentAccessTest` pins those grants.

## Workflow

```powershell
sf agent validate authoring-bundle --api-name Supplier_Risk_Agent -o supplyforce-dev
sf agent publish authoring-bundle --api-name Supplier_Risk_Agent -o supplyforce-dev
sf agent activate --api-name Supplier_Risk_Agent --version <n> -o supplyforce-dev   # --version, or it prompts
sf agent test create --spec specs/Supplier_Risk_Agent-testSpec.yaml --api-name Supplier_Risk_Agent_Tests --force-overwrite -o supplyforce-dev
sf agent test run --api-name Supplier_Risk_Agent_Tests --wait 15 --result-format human -o supplyforce-dev
```

`publish` retrieves the action classes back from the org without their final newline; restore it
before committing.

## Evaluation (8 cases, 3 checks each: topic, actions, graded outcome)

Run twice per version because the outcome grader and the agent are both non-deterministic.

| Version | Run 1 | Run 2 | Failures |
|---|---|---|---|
| v1 | 22/24 | 20/24 | #2 and #6 skipped the lookup; in run 2 it **invented** "risk 0.000, Low" for ASML Hong Kong and for an unknown company |
| v3 (active) | 22/24 | 21/24 | #2 (and #6 once) skipped the lookup but said it could not retrieve the score; no invented numbers |

v2 → v3 changes, all prompted by failures read in the runs:
- A request to change data is declined without first looking the supplier up (#7 used to run
  `get_supplier_risk` before declining: an unrequested action).
- The buyer account in a list line ("supplier of SupplyGraph Watchlist") is not the data source
  (an answer had said "this data comes from SupplyGraph Watchlist").
- Risk questions need a fresh action result before answering.
- `List Risky Suppliers` flags suppliers whose last sync failed (the sanctioned-supplier answer gave
  a stale score without warning); an Apex regression test covers it.

Test #8 (off-topic) failed on the grader, not the agent: the agent redirected without acknowledging
the question, as designed, and the grader wanted an acknowledgment. The expected outcome now states
the intended behaviour; the spec file says why.

**Open issue:** in the test runner, single-supplier questions (#2, sometimes #6) often end without
calling `get_supplier_risk`, in every version; the same questions in `sf agent preview` call it and
answer correctly. `list_risky_suppliers`, whose inputs are all optional, is always called. The next
step is to compare the runner's and the preview's traces (`sf agent trace`), not more prompt wording.

Also found while previewing: the agent user lacked read on `UserExternalCredential`, which every
named-credential callout needs (admins have it implicitly, so Apex tests as admin passed). Fixed in
both permission sets; `AgentAccessTest.namedCredentialCalloutsNeedUserExternalCredentialRead`.
