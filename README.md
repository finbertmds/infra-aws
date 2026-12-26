# Infrastructure settings

This repository groups AWS configuration and local infrastructure by purpose. Each directory contains its own setup instructions, configuration, scripts, and checks.

| Directory | Purpose |
| --- | --- |
| [`kubernetes-lab/`](kubernetes-lab/README.md) | Minikube on EC2 in Sydney with automatic stop four hours after boot |
| [`ec2-gpu-lab/`](ec2-gpu-lab/README.md) | Temporary GPU EC2 (g6.xlarge, NVIDIA L4, DLAMI) for one GPU lab at a time, first lab Qwen2.5-VL OCR, auto-stop four hours after boot |
| [`iam-mfa/`](iam-mfa/README.md) | MFA enforcement policy and deployment script for IAM users |
| [`tidb/`](tidb/README.md) | TiDB lab (1 PD + 1 TiKV + 1 TiDB on EC2) with time-boxed sessions and auto-stop |
| [`gitlab/`](gitlab/HUONG-DAN.txt) | GitLab CE and GitLab Runner on Mac mini for private repositories and CI/CD over LAN |
| [`explore-aws/`](explore-aws/README.md) | Independent Terraform labs for EC2, Lambda, DynamoDB, and RDS, plus [AWS Budgets cost alerts](explore-aws/budgets/README.md) |
| [`ai-platform/`](ai-platform/README.md) | AI platform: CloudFront → internal ALB → ECS Fargate (FastAPI, LangGraph, MCP) with Bedrock, RDS PostgreSQL, SQS workers, EventBridge Scheduler and GitLab OIDC CI |
| [`airbyte/`](airbyte/README.md) | Airbyte Community lab on EC2 with an S3 destination |
| [`airflow/`](airflow/README.md) | Apache Airflow lab on EC2 with CeleryExecutor and DAGs stored in S3 |
| [`data-platform-docs/`](data-platform-docs/MASTER_PLAN.md) | Architecture, deployment, and integration guides for TiDB, Airbyte, Airflow, and Dremio |
| [`data-platform-network/`](data-platform-network/README.md) | VPC peering, routes, and security group rules between the TiDB, Airbyte, Airflow, and Dremio VPCs (same or different accounts) |
| [`dremio/`](dremio/README.md) | Dremio OSS lab on EC2 for SQL queries against TiDB and S3 |
| [`glue/`](glue/README.md) | AWS Glue pipeline that validates and transforms S3 files before loading them into TiDB |
| [`metabase/`](metabase/README.md) | Metabase OSS on ECS Fargate + RDS PostgreSQL in Tokyo, separate dev and prod Terraform roots with production guardrails and GitHub Actions OIDC deploys |

Add future infrastructure settings in separate directories alongside the ones above.
