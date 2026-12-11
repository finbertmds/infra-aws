# AWS infrastructure settings

This repository groups AWS configuration by purpose. Each directory contains its own setup instructions, configuration, scripts, and checks.

| Directory | Purpose |
| --- | --- |
| [`budgets/`](budgets/README.md) | AWS Budgets cost alerts, IAM policies, and deployment workflow |
| [`iam-mfa/`](iam-mfa/README.md) | MFA enforcement policy and deployment script for IAM users |
| [`tidb/`](tidb/README.md) | TiDB lab (1 PD + 1 TiKV + 1 TiDB on EC2) with time-boxed sessions and auto-stop |

Add future AWS settings in separate directories alongside the ones above.
