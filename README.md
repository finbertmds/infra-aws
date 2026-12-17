# Infrastructure settings

This repository groups AWS configuration and local infrastructure by purpose. Each directory contains its own setup instructions, configuration, scripts, and checks.

| Directory | Purpose |
| --- | --- |
| [`kubernetes-lab/`](kubernetes-lab/README.md) | Minikube on EC2 in Sydney with automatic stop four hours after boot |
| [`budgets/`](budgets/README.md) | AWS Budgets cost alerts, IAM policies, and deployment workflow |
| [`iam-mfa/`](iam-mfa/README.md) | MFA enforcement policy and deployment script for IAM users |
| [`tidb/`](tidb/README.md) | TiDB lab (1 PD + 1 TiKV + 1 TiDB on EC2) with time-boxed sessions and auto-stop |
| [`gitlab/`](gitlab/HUONG-DAN.txt) | GitLab CE and GitLab Runner on Mac mini for private repositories and CI/CD over LAN |
| [`explore-aws/`](explore-aws/README.md) | Independent Terraform labs for EC2, Lambda, DynamoDB, and RDS |

Add future infrastructure settings in separate directories alongside the ones above.
