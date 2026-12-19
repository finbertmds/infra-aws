# Metabase on AWS: Cost Estimation

Region: Asia Pacific (Tokyo), `ap-northeast-1`. On-demand prices from the AWS Pricing API, retrieved 2026-12-19. 730 hours per month. USD, before tax, credits, Savings Plans or Reserved Instances.

These are estimates for the configuration in `environments/*/terraform.tfvars.example`. Real cost depends on traffic, log volume and data transfer. Check the bill after the first month and adjust.

## 1. Unit prices

| Item | Unit | USD |
|---|---|---|
| Fargate x86_64 | vCPU-hour | 0.05056 |
| Fargate x86_64 | GB-hour | 0.00553 |
| Fargate ARM64 | vCPU-hour | 0.04045 |
| Fargate ARM64 | GB-hour | 0.00442 |
| RDS PostgreSQL db.t4g.micro | Single-AZ / Multi-AZ hour | 0.025 / 0.050 |
| RDS PostgreSQL db.t4g.medium | Single-AZ / Multi-AZ hour | 0.101 / 0.202 |
| RDS gp3 storage | Single-AZ / Multi-AZ GB-month | 0.138 / 0.276 |
| RDS backup beyond free allocation | GB-month | 0.095 |
| NAT Gateway | hour | 0.062 |
| NAT Gateway data processed | GB | 0.062 |
| Public IPv4 address in use | hour | 0.005 |
| Application Load Balancer | hour | 0.0243 |
| ALB LCU | LCU-hour | 0.008 |
| Interface VPC endpoint | per AZ-hour | 0.014 |
| Interface VPC endpoint data | GB (first 1 PB) | 0.01 |
| WAF web ACL / rule | month | 5.00 / 1.00 |
| WAF requests | million | 0.60 |
| CloudWatch Logs ingestion (Standard) | GB | 0.76 |
| Vended logs delivered to S3 (flow logs) | GB (first 10 TB) | 0.38 |
| Secrets Manager | secret-month | 0.40 |
| KMS customer managed key | month | 1.00 |
| KMS requests | 10,000 | 0.03 |
| ECR storage | GB-month | 0.10 |

Not looked up in the Pricing API and estimated: Container Insights (about 10 USD per month for one small service), CloudWatch alarms (0.10 per standard alarm), S3 standard storage for logs.

## 2. DEV

| Item | Assumption | USD / month |
|---|---|---|
| ECS Fargate | 1 task, 0.5 vCPU, 2 GB, x86_64, 24x7 | 26.53 |
| RDS instance | db.t4g.micro Single-AZ | 18.25 |
| RDS storage | 20 GB gp3; backups within the free allocation | 2.76 |
| NAT Gateway | 1 x 730 h + 20 GB processed | 46.50 |
| Public IPv4 | NAT EIP + 2 ALB addresses | 10.95 |
| ALB | 730 h + 0.5 LCU average | 20.66 |
| CloudWatch | 2 GB logs, 9 alarms, 1 dashboard (first 3 free) | 2.62 |
| Secrets Manager | 2 secrets | 0.80 |
| KMS | 1 key + requests | 1.30 |
| ECR | about 2 GB | 0.20 |
| **Total** | | **~130** |

Budget alert: 150 USD.

## 3. PROD

| Item | Assumption | USD / month |
|---|---|---|
| ECS Fargate | 2 tasks, 2 vCPU, 4 GB, x86_64, 24x7 | 179.93 |
| RDS instance | db.t4g.medium Multi-AZ | 147.46 |
| RDS storage | 50 GB gp3 Multi-AZ | 13.80 |
| RDS backups | 14 days, about 50 GB beyond the free allocation | 4.75 |
| NAT Gateway | 2 x 730 h + 50 GB processed | 93.62 |
| Public IPv4 | 2 NAT EIPs + 2 ALB addresses | 14.60 |
| ALB | 730 h + 2 LCU average | 29.42 |
| WAF | 1 web ACL, 4 rules, 5 M requests | 12.00 |
| VPC Flow Logs | about 10 GB delivered to S3 (Parquet) + storage | 4.10 |
| ALB access logs | S3 storage | 0.30 |
| Container Insights | estimate | ~10 |
| CloudWatch Logs and alarms | 10 GB container + WAF logs, 9 alarms | 9.20 |
| Secrets Manager | 2 secrets | 0.80 |
| KMS | 1 key + requests | 1.50 |
| ECR | about 5 GB | 0.50 |
| RDS Enhanced Monitoring + log exports | 60 s interval, slow-query and upgrade logs | ~2 |
| **Total** | | **~524** |

Budget alert: 600 USD.

Autoscaling to the maximum of 4 tasks adds 179.93 per month if sustained, bringing PROD to about 704 USD and over budget. The 100% forecast notification fires in that case.

## 4. Combined

| | USD / month |
|---|---|
| DEV | ~130 |
| PROD (2 tasks) | ~524 |
| **DEV + PROD** | **~654** |
| PROD at 4 tasks sustained | ~704 |
| DEV + PROD with DEV off-hours schedule | ~625 |

Not included: the existing Route 53 hosted zone (0.50 per zone), DNS queries (alias queries to the ALB are free), data transfer out to users (the first 100 GB per month across the account is free, then about 0.114 per GB in Tokyo), Terraform state bucket (cents), CloudTrail.

## 5. ARM64 option

Moving to ARM64 after it passes the DEV smoke test:

| | x86_64 | ARM64 | Saving |
|---|---|---|---|
| DEV task (0.5 vCPU, 2 GB) | 26.53 | 21.22 | 5.31 |
| PROD task (2 vCPU, 4 GB) | 89.97 | 71.96 | 18.01 per task |
| PROD 2 tasks | 179.93 | 143.93 | 36.00 |

## 6. NAT Gateway vs VPC interface endpoints

Metabase needs outbound internet access for SMTP, Slack and any data source outside the VPC, so the NAT Gateway stays. Interface endpoints would add a private path for AWS APIs on top of it.

| Option | DEV | PROD |
|---|---|---|
| NAT only (chosen) | 1 NAT + EIP: 48.91 + data | 2 NAT + EIPs: 97.82 + data |
| Add 4 interface endpoints (`ecr.api`, `ecr.dkr`, `logs`, `secretsmanager`) in 2 AZs | +81.76 | +81.76 |
| Endpoints instead of NAT (only possible with no internet egress) | 32.85 more than NAT | 16.06 less than NAT |
| S3 gateway endpoint (included) | free | free |

The S3 gateway endpoint keeps ECR image layer downloads off the NAT, which is where most NAT data from image pulls would come from. Interface endpoints become worthwhile only if NAT data processing grows past roughly 1,300 GB a month (81.76 / 0.062), or if a security rule requires AWS API traffic to stay private. Toggle with `enable_interface_endpoints`.

## 7. What keeps costing when ECS desired count is 0

| Resource | DEV USD / month | Stops? |
|---|---|---|
| NAT Gateway(s) + EIPs | 48.91 (+ data) | No, billed per hour while it exists |
| ALB + its public IPv4 addresses | 25.04 | No |
| RDS instance | 18.25 | Only when the instance is stopped (max 7 days, then AWS starts it) |
| RDS storage and backups | 2.76 | No, billed while stopped |
| Secrets Manager, KMS | 2.10 | No |
| CloudWatch log storage, alarms, dashboard | ~1 | No |
| ECR storage | 0.20 | No |
| WAF web ACL and rules (prod) | 9.00 | No |
| Interface endpoints (if enabled) | 10.22 each per AZ | No |
| Container Insights (prod) | small | Mostly, no tasks means few metrics |

With ECS at 0 and RDS running, DEV still costs about 100 USD a month. With RDS also stopped, about 82.

## 8. DEV off-hours procedure

Weekdays 09:00–21:00 JST running (60 of 168 hours); evenings and weekends down.

```bash
scripts/dev-schedule.sh down
```

1. Disables alarm actions so the stopped service does not page anyone.
2. Sets the ECS desired count to 0 and waits until the service is stable.
3. Stops the RDS instance.

```bash
scripts/dev-schedule.sh up
```

1. Starts the RDS instance and waits until it is available.
2. Sets the desired count to `DEV_DESIRED_COUNT` (default 1) and waits for the service to be stable.
3. Re-enables alarm actions.

Safety:

- The script reads the environment from Terraform outputs and refuses anything except `dev`.
- Nothing is deleted. Data stays in RDS storage, snapshots, Secrets Manager and ECR.
- Terraform ignores `desired_count` drift, so a `terraform plan` while DEV is down shows no change for the service.
- AWS restarts a stopped RDS instance after 7 days. A weekday schedule stops it again the next evening.
- Run it from a workstation, a scheduled GitHub Actions job using the `dev` environment, or EventBridge Scheduler. There is no automatic shutdown for PROD and the script cannot target it.

Saving: about 17 USD (Fargate) and 12 USD (RDS instance) per month, so DEV drops from about 130 to about 101. Deleting NAT and ALB overnight would save more but changes DNS and adds re-creation risk, so it is not done.

## 9. Cost controls in place

- AWS Budgets per environment (`metabase-{env}-monthly`) on the `Stack` tag: 80% and 100% actual, 100% forecast. Activate the `Stack` cost allocation tag in Billing.
- ECR lifecycle keeps 10 / 30 images.
- Log retention 7 / 30 days; S3 logs expire after `log_bucket_retention_days`.
- Flow logs in Parquet to S3 instead of CloudWatch Logs (0.38 vs 0.76 per GB).
- Performance Insights on the free 7-day tier.
