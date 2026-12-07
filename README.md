# CloudStrike: Workload Identity Access Lab

CloudStrike is the laboratory for a cybersecurity graduate capstone. It tests one question in Amazon Web Services (AWS) and Microsoft Azure: when an excessive storage permission is removed from a workload identity, is the prohibited request blocked while the required work still succeeds?

Northstar Digital Solutions is a fictional document-processing company, and every document in the lab is synthetic.

![Lab architecture](docs/diagrams/Lab%20Architecture.png)

## Design

- Terraform builds one EC2 instance with an instance role in AWS and one Linux VM with a managed identity in Azure, each with four storage areas: own documents, another department's documents, a shared reference and an output area.
- The secure state is the default. Four presets each add a single excessive permission so that its effect can be observed and then removed.
- A probe on each VM sends three registered requests with the workload's own identity and labels each one `ALLOW`, `DENY` or `ERROR`. An `ERROR` is never counted as a denial.
- CloudTrail S3 data events and Azure Blob diagnostic logs provide an independent record of each request.

| Preset | Extra permission | Request expected to change from ALLOW to DENY |
| --- | --- | --- |
| `aws-excess-read` | `s3:GetObject` on the other department's prefix | Read another department's document |
| `aws-unnecessary-write` | `s3:PutObject` on the reference prefix | Overwrite the shared reference |
| `azure-excess-read` | Storage Blob Data Reader on the other container | Read another department's document |
| `azure-unnecessary-write` | Storage Blob Data Contributor on the reference container | Overwrite the shared reference |

Four scenarios, three cases, two states and three trials give 72 evaluations.

## Quick start

Run the offline checks from the `lab` folder with Terraform 1.17.2 and Python 3.13 or later. No cloud account is needed.

```bash
bash scripts/Invoke-Preflight.sh --offline-only --initialize-providers
```

The checks cover Terraform formatting and validation, 8 mocked Terraform runs, 14 Python tests and 10 capture-integrity checks. The same checks run in the [CI workflow](.github/workflows/lab-ci.yml). To deploy the lab, follow [lab/README.md](lab/README.md).

## Repository layout

| Path | Contents |
| --- | --- |
| [lab](lab/) | Terraform configuration, presets, probes, helpers, tests and the planning cost estimate |
| [templates](templates/) | Access matrix, the 72-row evaluation plan and blank record templates |
| [docs](docs/) | Diagrams, the training lesson and the [validation log](docs/VALIDATION.md) |
| [SOURCE_MANIFEST.json](SOURCE_MANIFEST.json) | Size and SHA-256 hash of every file |

## Status

The lab was run as a secure pilot followed by three trial sessions, each on a clean deployment that was removed at the end of the session. The results are reported in the Task 3 capstone report. Raw evidence, filled records, credentials, account identifiers and Terraform state are kept privately and are not part of this repository.
