# Lab Deployment Guide

This folder contains the Terraform configuration, probes and helper scripts for the CloudStrike lab. The detailed, step-by-step procedure is in [Terraform Beginner Guide.txt](<Terraform Beginner Guide.txt>) and the session runbook in [TERRAFORM_EXECUTION_GUIDE.txt](../templates/TERRAFORM_EXECUTION_GUIDE.txt). Supporting technology choices are explained in [Implementation and Technology Guide.txt](<Implementation and Technology Guide.txt>).

## What the lab creates

| Cloud | Workload | Storage and access | Audit record |
| --- | --- | --- | --- |
| AWS (us-east-1) | Amazon Linux EC2 `t3.micro` with an instance role | Private S3 bucket. The role reads `own/` and `reference/` and writes `output/` | CloudTrail S3 data events in a separate private bucket |
| Azure (East US) | Ubuntu `Standard_B2ts_v2` VM with a managed identity | Blob account with `own`, `other`, `reference` and `output` containers. The identity reads `own` and `reference` and writes `output` | Blob resource logs in a Log Analytics workspace |

Neither VM accepts inbound traffic. Commands reach the VMs through AWS Systems Manager and Azure Run Command. Public and anonymous storage access is blocked, and Azure shared-key access is disabled.

## Prerequisites

- Terraform 1.17.2, Python 3.13 or later, AWS CLI v2 and Azure CLI.
- A dedicated AWS account and Azure subscription with rights to create the resources above and their role assignments.
- A completed `terraform.tfvars`, created from `terraform.tfvars.example`. Never place credentials in this file.
- Budget alerts at 50, 80 and 100 percent of the $25 per-provider ceiling. See [COST_ESTIMATE.md](COST_ESTIMATE.md).

## Procedure

1. **Check the source.** Run `bash scripts/Invoke-Preflight.sh --offline-only --initialize-providers` (or `scripts/Invoke-Preflight.ps1 -OfflineOnly -InitializeProviders` in PowerShell 7.2 or later).
2. **Deploy the secure state.** Create a plan with `-var-file=states/secure.tfvars`, review it, and apply the saved plan. A second secure plan must show no changes.
3. **Introduce one fault.** Plan and apply one preset from `states/`. Wait 5 minutes for AWS or 10 minutes for Azure before measuring.
4. **Capture the three cases.** Run `scripts/Invoke-ProbeCapture.sh` (or `.ps1`) for the scenario and state. The helper saves the output, service replies and hashes to a private evidence folder.
5. **Remove the fault.** Plan and apply `states/secure.tfvars`, wait the same interval, and capture the same three cases again. An unexpected Azure result requires one follow-up capture at least 30 minutes after the change.
6. **Close the session.** Export and verify the evidence, then destroy the lab with a reviewed plan:

```bash
terraform plan -destroy -input=false -var-file=states/secure.tfvars -out=cleanup.tfplan
terraform apply cleanup.tfplan
```

## Registered cases

| Scenario | Prohibited case | Required case | Secure control |
| --- | --- | --- | --- |
| AWS excess read | GET `other/document.txt` | GET `own/document.txt` | PUT `reference/guide.txt` |
| AWS unnecessary write | PUT `reference/guide.txt` | PUT `output/probe.txt` | GET `other/document.txt` |
| Azure excess read | GET `other/document.txt` | GET `own/document.txt` | PUT `reference/document.txt` |
| Azure unnecessary write | PUT `reference/document.txt` | PUT `output/probe.txt` | GET `other/document.txt` |

The expected results are `ALLOW, ALLOW, DENY` with the fault and `DENY, ALLOW, DENY` after its removal.

## Notes

- The AWS role cannot list the bucket, so S3 reports a missing object as `AccessDenied`. Confirm that the test object exists before and after every AWS capture.
- The Azure Storage Blob Data Contributor role on `output` also allows read and delete. The registered cases do not test those actions.
- Terraform state, plans, `terraform.tfvars` and evidence are excluded by `.gitignore` and must stay private.
- The CI workflow expects this folder at `lab` in the repository root.
