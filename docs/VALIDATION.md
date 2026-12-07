# Source Validation Log

This log records the offline checks of the source code. The checks use mocked cloud providers, so they show what the source declares, not what a cloud account enforces. The source changes listed through 30 November 2026 were made before the design freeze and the first deployment.

## Standard check

Run from the `lab` folder:

```bash
bash scripts/Invoke-Preflight.sh --offline-only --initialize-providers
```

Expected result: Terraform formatting and validation pass, 8 mocked Terraform runs pass, 14 Python tests pass and 10 capture-integrity checks pass.

## Tool versions

Terraform 1.17.2 (earlier checks used 1.17.0), AWS provider 6.71.0, AzureRM provider 4.81.0, Python 3.13 and 3.14, PowerShell 7.2 or later.

## History

| Date (2026) | Change | Result |
| --- | --- | --- |
| 15 November | Initial validation of the Task 2 source | Formatting, validation, 8 mocked runs, 14 Python tests and 10 capture checks passed |
| 17 November | PowerShell capture helper corrected; Bash versions of both helpers and the capture test added | All checks passed in PowerShell and Bash |
| 18 November | CI workflow runs the Bash capture test | Workflow lint reported no findings |
| 25 November | Linux package hashes added to the provider lock file | All checks passed on Linux |
| 27 November | EC2 instance made dependent on the internet gateway for orderly teardown | All checks passed |
| 30 November | Explicit empty inbound rule list on the AWS security group; network, versioning and audit assertions added to the mocked tests | All checks passed; 14 deliberate defects were each detected |
| 30 November | Terraform updated to 1.17.2; configuration compared with the provider documentation | All checks passed; 28 deliberate defects were each detected |
| 3 December | Guide wording and README revised | No source change |
| 4 December | Planning files removed from the public copy | No source change |
| 6 December | Folders renamed to `lab` and `templates`; README status and Markdown documentation simplified | No source change; all checks passed and the manifest was regenerated |

Permissions, identities, images, fixtures, presets and the registered cases did not change in any entry.
