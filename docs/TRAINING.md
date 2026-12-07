# Operator Training Lesson

This 60-minute self-paced lesson prepares the operator to run the CloudStrike lab. It is the planned version of the lesson; completion times, corrections and answers are kept in a private copy of [record 09](../templates/records/09_Training_Record.txt).

| Time | Activity | Check |
| --- | --- | --- |
| 0–15 min | Review the access matrix, the architecture and the operator and workload identities. | Name each prohibited boundary and its required operation. |
| 15–35 min | Review the source checks, the secure defaults, the fault presets and the plan-review steps. | Explain how to select one fault and recognize an unrelated change. |
| 35–50 min | Trace one capture from readiness to the saved output and the audit record. | Distinguish ALLOW, DENY and ERROR. |
| 50–60 min | Review rollback, evidence export, teardown and the billing check. | Explain why a finished command alone does not prove removal. |

## Knowledge check

1. **Why is ERROR not counted as DENY?** A transport, authentication or missing-file problem does not show an authorization decision.
2. **Why are the required cases tested?** Removing all access would interrupt the application and would not meet the objective.
3. **Why record the object version and hash?** A write with identical bytes still creates a new version, which shows that the write was allowed.
4. **Does the Azure Contributor role allow only writing?** No. It also allows read and delete within its scope, which is recorded as residual risk.
5. **What supports closure of a session?** A return to the secure state, verified evidence, a reviewed teardown and an inventory and billing check.

The exact session steps are in the [runbook](../templates/TERRAFORM_EXECUTION_GUIDE.txt).
