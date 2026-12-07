# Evidence PDF Checklist

The supporting evidence is submitted as a PDF separate from the Task 3 report. Index each item in `evidence_manifest.csv` with an evidence ID, UTC capture time, source and SHA-256 hash.

## Contents

1. Cover page with the lab name, scope and session dates.
2. Deployment: Terraform version, validation result, reviewed secure plan and resource inventory.
3. Access design: business-access matrix, AWS policy and Azure role-assignment exports, fixture hashes.
4. Results: summary of the 72 evaluations with excerpts of the raw output for each scenario and state.
5. Audit records: matching CloudTrail and Azure Blob log entries, with any gaps noted.
6. Remediation: plans before and after each fault removal, and any follow-up capture.
7. Closure: teardown output, inventory checks and cost records for each session.
8. Training record.

## Privacy

- Redact credentials, tokens, account and subscription identifiers and personal information.
- Never include Terraform state or unredacted command output.
- Keep the original exports privately and use redacted copies in the PDF.
- Use a valid file name, such as `Task 3 Supporting Evidence.pdf`, and keep the file under 200 MB.
