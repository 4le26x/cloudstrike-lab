# Workload Identity Access Review and Remediation Procedure (Draft)

**Status:** Draft prepared before deployment. The adopted version 1.1 is reproduced in Appendix B of the Task 3 capstone report.

## Scope

This procedure applies to the lab's AWS EC2 instance role and Azure VM managed identity that access synthetic S3 and Blob objects. One student performs the modeled roles of application owner, cloud administrator, security assessor and sponsor, and records each decision.

## Access rule

Grant a workload only the access approved in the business-access matrix. The AWS role may read `own/` and `reference/` and write `output/`. The Azure identity has reader roles on `own` and `reference` and a contributor role on `output`. Neither may read `other` or write `reference`. The Azure contributor role also allows read and delete in `output`; record this as residual scope.

## Review schedule

Review at deployment, after every permission change, after any unexplained result, after a redeployment and monthly while the lab exists.

## Review steps

1. Confirm the matrix version, fixture hashes, workload identities and Terraform lock file.
2. Run `terraform fmt -check`, `terraform validate` and a reviewed `terraform plan`. Reject unexpected changes.
3. Export the AWS policies and Azure role assignments and compare them with the matrix.
4. Run the three registered cases from inside the workload VM and record each result as `ALLOW`, `DENY` or `ERROR`. Treat `ERROR` as inconclusive.
5. Match each result with its CloudTrail or Azure Blob log record. A missing log entry does not establish an outcome.
6. If a prohibited request is allowed, preserve the evidence, remove only that permission through a reviewed Terraform plan, wait for propagation and repeat the same cases.
7. Record the results, exports, hashes, exceptions and residual risk.

## Failure and rollback

If a required operation is denied, stop, preserve the evidence and return to the secure baseline through a reviewed Terraform plan. Never restore an excessive grant to recover functionality. A time-limited exception requires the sponsor's approval, an owner and an expiry date.

## Records

Keep plans, exports, probe results, audit records, hashes, costs and teardown proof in private storage, indexed by evidence ID and UTC time.

## References

- [NIST SP 800-53 Rev. 5, AC-6 Least Privilege](https://csrc.nist.gov/pubs/sp/800/53/r5/upd1/final)
- [AWS IAM security best practices](https://docs.aws.amazon.com/IAM/latest/UserGuide/best-practices.html)
- [Azure built-in roles for Storage](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/storage)
