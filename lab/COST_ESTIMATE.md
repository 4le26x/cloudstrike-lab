# Planning Cost Estimate

This estimate was prepared before deployment to set the lab budget. Rates were checked on 15 November 2026 against the official public price lists for AWS US East (N. Virginia) and Azure East US. The actual charges are reported in the Task 3 capstone report.

## Summary

| Provider | Monthly model | 35-day model | Spending ceiling |
| --- | ---: | ---: | ---: |
| AWS | $0.98 | $1.08 | $25 |
| Azure | $5.59 | $6.31 | $25 |
| **Combined** | **$6.57** | **$7.38** | **$50** |

The 35-day model covers 11 November to 15 December 2026 (840 hours) with 20 running hours per VM. It assumes the free Azure log-ingestion allowance is available. If all 0.35 GB of logs are billed at $2.30 per GB, Azure becomes $7.11 and the combined total $8.19.

## Main rates

| Resource | Rate |
| --- | --- |
| AWS EC2 `t3.micro` Linux | $0.0104 per hour |
| AWS public IPv4 | $0.005 per hour |
| AWS gp3 volume, 8 GiB | $0.08 per GiB-month |
| AWS S3 Standard storage | $0.023 per GB-month |
| AWS CloudTrail S3 data events | $0.10 per 100,000 events |
| Azure `Standard_B2ts_v2` Linux | $0.0104 per hour |
| Azure Standard HDD S4 disk | $1.536 per month |
| Azure Standard static public IP | $0.005 per hour |
| Azure Blob Hot LRS storage | $0.0208 per GiB-month |
| Azure Monitor log ingestion | First 5 GB per month free; then $2.30 per GB |

The detailed price records are in the [pricing](pricing/) folder.

## Calculation

```text
AWS 35 days   = .208 + .10 + (.64 + .023) * 840/730 + .005 + .0004 + .001 = 1.0773  -> $1.08
Azure 35 days = .208 + (1.536 + .0208) * 840/730 + 4.20 + .108          = 6.3074  -> $6.31
Combined      = 7.3847 -> $7.38; with all logs billed: 7.3847 + .805    -> $8.19
```

## Cost controls

- Set budget alerts at 50, 80 and 100 percent of each $25 ceiling. Alerts notify; they do not stop spending.
- Destroy the lab at the end of each session after exporting the evidence.
- Taxes, network transfer and disk transactions are not included.
