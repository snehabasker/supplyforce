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

## Evaluation

Main spec: 9 cases x 3 checks (topic, actions, graded outcome). Diagnostic spec
(`specs/Supplier_Risk_Agent_Diag-testSpec.yaml`): 8 wordings of single-supplier questions. Each run
twice per version: the agent and the outcome grader are both non-deterministic.

| Version | Main runs | Single-supplier lookups skipped | Notes |
|---|---|---|---|
| v1 | 22/24, 20/24 (8-case spec) | #2 in both runs, #6 once | Run 2 **invented** "risk 0.000, Low" for ASML Hong Kong and for an unknown company |
| v3 | 22/24, 21/24, 22/24 (8-case spec) | 1 of 16 in the diagnostic runs, plus #2 in every main run | The diagnostic skip **invented** "0.093, Low" for ASML Hong Kong (real: 0.276) |
| v4 (active) | 27/27, 24/27 | **0 of 24** | Run 2: two *list* questions answered with an empty preamble ("Here are your sanctioned suppliers...") without calling the action; nothing invented |

What changed, each prompted by a failure read in a run:
- v2: a change request is declined without first looking the supplier up (it used to run
  `get_supplier_risk` before declining: an unrequested action); the buyer account in a list line is
  not the data source; `List Risky Suppliers` flags suppliers whose last sync failed.
- v3: a risk question needs a fresh action result before answering (v2's "decline without running
  any action" was read too broadly and suppressed lookups).
- v4: **ambiguous names**. "How risky is ASML?" used to answer for ASML Hong Kong, the riskiest
  partial match, without mentioning ASML Holding. `GetSupplierRiskAction` now returns found = false
  with the candidates when several suppliers match and none exactly, and the agent asks which one.
  Apex regression tests cover the ambiguous, exact and single-match paths.

Diagnosis of the skipped lookups (v3): Apex debug logs for the agent user showed one successful
call per case that invoked an action and none for the skipped case, so the action never ran: no
error was swallowed. The same utterance at another position in another test passed 2/2, so it is
not the wording either. It is the model sometimes answering, or narrating what it will do, instead
of calling the tool.

**Grader caveats.** Off-topic case: the agent redirects without acknowledging the question, by
design; the grader wanted an acknowledgment, so the expected outcome now states the design. In v4
main run 2 the grader *passed* an outcome that named no supplier at all. Treat `actions_assertion`
as the reliable check and read outcome failures and passes before trusting them.

**Open:** list questions occasionally get a preamble instead of an action call (2 of 6 in v4).
Instructions alone reduce but do not remove tool-skipping; the next lever is structural (for
example a deterministic `run` of the list action when the question has no supplier name), not more
wording.

Also found while previewing: the agent user lacked read on `UserExternalCredential`, which every
named-credential callout needs (admins have it implicitly, so Apex tests as admin passed). Fixed in
both permission sets; `AgentAccessTest.namedCredentialCalloutsNeedUserExternalCredentialRead`.
