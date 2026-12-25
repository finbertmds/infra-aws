# Metabase on AWS: Implementation Plan

> Current deployment workflow: GitHub Actions for Metabase have been removed. Use the local workflow in [deployment.md](deployment.md); CI/CD references below describe the original plan.

Status: **Approved 2026-12-19 with default decisions. Phases 0–6 implemented as code; nothing deployed.** Phases 7 (bootstrap + DEV apply) and 8 (PROD) each need a separate go-ahead because they create billable resources.

## 0. Implementation status and changes from the draft

| Area | Draft | Implemented | Why |
|---|---|---|---|
| Module composition | Environment roots call each module | Roots call one `modules/stack`, which calls the others | Roots stay a single module call; no wiring duplicated between dev and prod |
| Application DB login | Separate `metabase` role created by a one-off `psql` task | RDS master user named `metabase`, used by Metabase | The instance only holds Metabase's schema, so a second role adds a bootstrap task without reducing reach |
| DB password | RDS-managed master secret | Ephemeral password written with `password_wo` and `secret_string_wo` | Value never in state or plan; one secret per environment instead of two |
| `/metabase/{env}/database` contents | user, password, host, port, dbname | `username`, `password` | Host and port are plain settings and unknown before the first apply |
| Version upgrade | Scale to 1, deploy, scale back | Deploy with minimum healthy 0% / maximum 100% | Same effect (versions never overlap) with no extra step; validation blocks 0% / 200% |
| PR plan role | `metabase-readonly-plan` for pull requests | `metabase-prod-plan` for the `prod-plan` GitHub environment | PRs get offline checks only; the read-only role plans PROD before approval |
| Cross-variable checks | Preconditions | Root variable validations (Terraform ≥ 1.9 allows cross-variable references) | Errors appear earlier and can be tested with `expect_failures` |
| ECS desired count | Variable | Set at creation, then ignored | Autoscaling and the DEV schedule own the running count |
| AZ selection | Filter by instance support | Pinned by `availability_zone_ids` (`apne1-az4`, `apne1-az1`) | All Tokyo AZs support the instance classes; pinning keeps subnets stable if AWS adds an AZ (Checkov CKV_AWS_394) |
| Budget filter | `Project` and `Environment` tags | `Stack` tag (`metabase-{env}`) | Two TagKeyValue filters are OR'ed by AWS Budgets |
| Makefile | `AUTO_APPROVE` for dev | `make apply` applies the saved plan from `make plan`; prod adds typed confirmations and a snapshot | A saved plan needs no auto-approve flag |
| Provider | `~> 6.46` | `~> 6.46`, locked at 6.75.0; random 3.9.1 | Latest at implementation time |


Last reviewed: 2026-12-19

## 1. Scope

Deploy Metabase OSS on ECS Fargate with an RDS PostgreSQL application database in AWS Tokyo (`ap-northeast-1`), as two independent environments, `dev` and `prod`, built from shared Terraform modules. No staging environment.

Baseline note: no earlier Metabase plan exists in this repository or in previous sessions, so this document is the baseline. All requirements from the 2026-12-19 requirement update are folded in.

Out of scope for now: SSO/SAML (Pro feature), data-source databases (Metabase connects to them, this project does not create them), cross-region disaster recovery, a staging environment.

## 2. Repository layout

New top-level directory `metabase/`, following the layout already used by `ai-platform/infra`.

```text
metabase/
├── README.md
├── CLAUDE.md
├── Makefile
├── .gitignore
├── .tflint.hcl
├── bootstrap/                      # one root per account: state bucket, GitHub OIDC provider, deploy roles
│   ├── main.tf  variables.tf  outputs.tf  providers.tf  versions.tf
│   ├── terraform.tfvars.example
│   └── .terraform.lock.hcl
├── modules/
│   ├── network/        # VPC, 3 subnet tiers x 2 AZ, NAT (single | per_az), S3 gateway endpoint, optional interface endpoints, flow logs
│   ├── log_bucket/     # S3 bucket for ALB access logs and flow logs
│   ├── alb/            # ALB, listeners 80→443, target group, ACM cert, Route 53 alias, SG
│   ├── waf/            # Regional Web ACL + logging
│   ├── ecr/            # repository, lifecycle, scanning
│   ├── kms/            # environment CMK
│   ├── secrets/        # /metabase/{env}/database, /metabase/{env}/encryption-key (write-only values)
│   ├── rds/            # PostgreSQL, subnet group, parameter group, SG, guardrail preconditions
│   ├── ecs_service/    # cluster, task def, service, IAM roles, autoscaling, log group
│   ├── monitoring/     # SNS, alarms, dashboard
│   └── budget/         # AWS Budgets monthly budget + notifications
├── environments/
│   ├── dev/   main.tf variables.tf outputs.tf providers.tf versions.tf backend.tf backend.hcl.example terraform.tfvars.example .terraform.lock.hcl
│   └── prod/  (same files) + guardrails.tf
├── scripts/
│   ├── check-env-config.sh          # cross-checks tfvars.example keys against declared variables
│   ├── smoke-test.sh                # /api/health, login page, TLS, version header
│   ├── promote-image.sh             # crane copy by digest dev → prod
│   ├── dev-schedule.sh              # off-hours scale down / up for DEV
│   └── rds-snapshot.sh              # pre-deploy snapshot for PROD
└── docs/
    ├── plan.md  architecture.md  cost-estimation.md  deployment.md  security.md
```

Repository root additions:

- Metabase GitHub Actions workflows have been removed; use the local Makefile and scripts.
- A row for `metabase/` in the root `README.md` table.

`README.md` and `CLAUDE.md` in the deliverables list are created inside `metabase/`. The root `README.md` gets a single row. Say so if you meant the repository root `CLAUDE.md` instead.

Environment roots only compose modules. `environments/dev/main.tf` and `environments/prod/main.tf` call the same modules with different inputs; PROD adds `guardrails.tf` (preconditions and the destroy guard). No resource is defined in both roots.

## 3. Terraform conventions

| Item | Decision |
|---|---|
| Terraform | `required_version = ">= 1.11.0, < 2.0.0"`. 1.10 is the floor for S3 native locking; 1.11 is needed for write-only arguments used for secrets. Local version is 1.17.2. |
| AWS provider | `~> 6.46` (matches other roots in this repo), lock file committed per root |
| Other providers | `hashicorp/random ~> 3.7` (ephemeral `random_password`) |
| Backend | `backend "s3" {}` partial config, `use_lockfile = true`, `encrypt = true` |
| Isolation | Separate root modules, no workspaces |
| Style | HashiCorp style guide; `terraform fmt -recursive`; tflint with the AWS ruleset |
| Tags | Provider `default_tags`: `Project`, `Environment`, `ManagedBy`, `Owner`, `CostCenter` + `additional_tags` |

## 4. Variable contract

The authoritative list is `environments/*/variables.tf` (73 variables) and the two `terraform.tfvars.example` files; `scripts/check-env-config.sh` keeps them in step. Added during implementation: `rds_password_version`, `ecs_deployment_minimum_healthy_percent`, `ecs_deployment_maximum_percent`, `availability_zone_ids` (AZs pinned by ID), `rds_monitoring_interval` (Enhanced Monitoring).

This is the list the `terraform.tfvars.example` files will contain. Every key maps to a declared variable in `environments/{env}/variables.tf`. `scripts/check-env-config.sh` fails CI if the example and the declarations drift.

Legend: **REQ** = no default, user must set. Values in the DEV/PROD columns are what the example files will hold.

### General

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `project_name` | string | `"metabase"` | metabase | metabase | `^[a-z][a-z0-9-]{1,15}$` |
| `environment` | string | none (set in root) | dev | prod | must equal the root's own environment (`dev` root rejects `prod`) |
| `aws_region` | string | `"ap-northeast-1"` | ap-northeast-1 | ap-northeast-1 | `^[a-z]{2}-[a-z]+-\d$` |
| `timezone` | string | `"Asia/Tokyo"` | Asia/Tokyo | Asia/Tokyo | non-empty |
| `allowed_account_ids` | list(string) | **REQ** | `["111111111111"]` placeholder | placeholder | 12 digits each; set on the provider so a wrong profile fails |

### Networking

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `vpc_cidr` | string | none | 10.10.0.0/16 | 10.20.0.0/16 | `can(cidrhost(...))`, prefix `/16`–`/20` |
| `az_count` | number | 2 | 2 | 2 | 2–3 |
| `nat_gateway_mode` | string | `"single"` | single | per_az | `single` or `per_az`; prod requires `per_az` |
| `enable_interface_endpoints` | bool | false | false | false | |
| `interface_endpoint_services` | list(string) | `["ecr.api","ecr.dkr","logs","secretsmanager"]` | default | default | |
| `enable_vpc_flow_logs` | bool | false | false | true | prod requires true |
| `flow_logs_traffic_type` | string | `"REJECT"` | REJECT | ALL | `ACCEPT`, `REJECT`, `ALL` |

### Metabase

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `metabase_image` | string | **REQ** | `<acct>.dkr.ecr.ap-northeast-1.amazonaws.com/metabase-dev@sha256:<digest>` | same pattern, `metabase-prod` | DEV: tag or digest; PROD: ECR digest regex only |
| `metabase_version` | string | **REQ** | v0.66.1 | v0.66.1 | `^v\d+\.\d+\.\d+$`; used for tagging and upgrade detection |
| `metabase_hostname` | string | **REQ** | metabase-dev.example.com | metabase.example.com | FQDN |
| `metabase_app_db_pool_size` | number | 15 | 15 | 15 | 5–50 |
| `metabase_java_max_ram_percentage` | number | 75 | 75 | 75 | 50–85 |
| `metabase_extra_environment` | map(string) | `{}` | `{}` | `{}` | keys must not start with `MB_DB_` or equal `MB_ENCRYPTION_SECRET_KEY` |

### ECS Fargate

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `ecs_cpu` | number | none | 512 | 2048 | Fargate valid values |
| `ecs_memory` | number | none | 2048 | 4096 | valid for chosen CPU (precondition) |
| `ecs_cpu_architecture` | string | `"X86_64"` | X86_64 | X86_64 | `X86_64` or `ARM64` |
| `ecs_desired_count` | number | none | 1 | 2 | prod `>= 2` |
| `ecs_enable_autoscaling` | bool | false | false | true | |
| `ecs_min_capacity` | number | 1 | 1 | 2 | `<= desired <= max`; prod `>= 2` |
| `ecs_max_capacity` | number | 2 | 2 | 4 | |
| `ecs_autoscaling_cpu_target` | number | 60 | 60 | 60 | 20–90 |
| `ecs_autoscaling_memory_target` | number | 75 | 75 | 75 | 20–90 |
| `ecs_health_check_grace_period` | number | 300 | 300 | 300 | 60–900 |
| `enable_ecs_exec` | bool | false | true | false | prod must be false |
| `enable_container_insights` | bool | false | false | true | |

### RDS PostgreSQL

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `rds_engine_version` | string | `"17.7"` | 17.7 | 17.7 | `^1[5-8]\.\d+$` |
| `rds_instance_class` | string | none | db.t4g.micro | db.t4g.medium | `^db\.` |
| `rds_multi_az` | bool | false | false | true | prod must be true |
| `rds_allocated_storage` | number | none | 20 | 50 | 20–1000 |
| `rds_max_allocated_storage` | number | none | 50 | 200 | `>= allocated` |
| `rds_backup_retention_days` | number | 7 | 3 | 14 | 1–35; prod `>= 7` |
| `rds_backup_window` | string | `"17:00-18:00"` (02:00 JST) | default | default | `hh:mm-hh:mm` UTC |
| `rds_maintenance_window` | string | `"sun:18:30-sun:19:30"` (Mon 03:30 JST) | default | default | |
| `rds_deletion_protection` | bool | false | false | true | prod must be true |
| `rds_skip_final_snapshot` | bool | true | true | false | prod must be false |
| `rds_performance_insights` | bool | true | true | true | |

Storage encryption is not a variable; it is always on.

### ALB

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `alb_deletion_protection` | bool | false | false | true | prod must be true |
| `alb_idle_timeout` | number | 300 | 300 | 300 | 60–4000 (long Metabase queries) |
| `enable_alb_access_logs` | bool | false | false | true | prod must be true |
| `log_bucket_retention_days` | number | 90 | 30 | 365 | |

### DNS and TLS

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `route53_zone_name` | string | **REQ** | example.com | example.com | existing public hosted zone |
| `acm_certificate_arn` | string | `null` | null (issue new) | null | ARN in same region when set |
| `alb_ssl_policy` | string | `"ELBSecurityPolicy-TLS13-1-2-2021-06"` | default | default | |

### Security

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `alb_ingress_cidrs` | list(string) | `[]` | office/VPN CIDR placeholder | placeholder | valid CIDRs; `0.0.0.0/0` requires the two below |
| `allow_public_ingress` | bool | false | false | false | |
| `public_ingress_approval_ref` | string | `""` | "" | "" | non-empty when `allow_public_ingress` |
| `enable_waf` | bool | false | false | true | prod must be true |
| `waf_rate_limit` | number | 2000 | 2000 | 2000 | 100–2,000,000 per 5 min |
| `kms_deletion_window_days` | number | 30 | 7 | 30 | 7–30; prod 30 |
| `secret_recovery_window_days` | number | 30 | 7 | 30 | 7–30; prod 30 |

No secret value appears in any variable. Database password and encryption key are generated by ephemeral resources and written with write-only arguments.

### ECR

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `ecr_image_retention_count` | number | 10 | 10 | 30 | 1–1000 |
| `ecr_scan_on_push` | bool | true | true | true | |

### Monitoring

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `log_retention_days` | number | 7 | 7 | 30 | allowed CloudWatch values |
| `alarm_email_addresses` | list(string) | `[]` | placeholder | placeholder (**REQ** for prod) | email regex; prod non-empty |
| `alarm_5xx_threshold` | number | 10 | 10 | 10 | per 5 min |

### Backup

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `pre_deploy_snapshot` | bool | false | false | true | read by the pipeline via `terraform output`, not by resources |
| `manual_snapshot_retention_count` | number | 5 | 2 | 10 | used by `rds-snapshot.sh` to prune old manual snapshots |

`rds_backup_retention_days`, windows, and final snapshot live under RDS.

### Budget

| Variable | Type | Default | DEV | PROD | Validation |
|---|---|---|---|---|---|
| `monthly_budget_usd` | number | none | 150 | 600 | `> 0` |
| `budget_alert_emails` | list(string) | **REQ** | placeholder | placeholder | email regex, non-empty |
| `budget_alert_thresholds` | list(number) | `[80, 100]` | default | default | 1–200 |

### Resource tags

| Variable | Type | Default | DEV | PROD |
|---|---|---|---|---|
| `owner` | string | **REQ** | team placeholder | team placeholder |
| `cost_center` | string | **REQ** | placeholder | placeholder |
| `additional_tags` | map(string) | `{}` | `{}` | `{}` |

## 5. State, IAM, and backends

### 5.1 State

| | DEV | PROD |
|---|---|---|
| Bucket (single account) | `metabase-tfstate-<account>-apne1` | same bucket |
| Bucket (separate accounts) | `metabase-tfstate-<dev-account>-apne1` | `metabase-tfstate-<prod-account>-apne1` |
| Key | `metabase/dev/terraform.tfstate` | `metabase/prod/terraform.tfstate` |
| Lock | `metabase/dev/terraform.tfstate.tflock` | `metabase/prod/terraform.tfstate.tflock` |

Bucket: versioning on, SSE-KMS, block public access, TLS-only policy, object lock not used (it conflicts with lock-file deletes).

`backend.hcl.example`:

```hcl
bucket       = "metabase-tfstate-REPLACE_ACCOUNT_ID-apne1"
key          = "metabase/dev/terraform.tfstate"
region       = "ap-northeast-1"
encrypt      = true
use_lockfile = true
# kms_key_id = "alias/metabase-tfstate"
```

Init: `terraform init -backend-config=backend.hcl`.

### 5.2 Roles

Created by `bootstrap/` in each account:

| Role | Trust | State access | Resource access |
|---|---|---|---|
| `metabase-dev-deploy` | GitHub OIDC, `sub = repo:finbertmds/infra-aws:environment:dev` | RW on `metabase/dev/*`; explicit deny on `metabase/prod/*` | Resources named `metabase-dev-*` or tagged `Environment=dev` |
| `metabase-prod-deploy` | GitHub OIDC, `sub = repo:finbertmds/infra-aws:environment:prod` | RW on `metabase/prod/*` | Resources for prod; explicit deny `rds:DeleteDBInstance`, `rds:ModifyDBInstance` with deletion protection off, `kms:ScheduleKeyDeletion`, `secretsmanager:DeleteSecret` |
| `metabase-prod-breakglass` | Named IAM principals with MFA, no OIDC | RW on `metabase/prod/*` | Decommission only; CloudTrail alert on assume |
| `metabase-prod-plan` | GitHub OIDC, `sub = repo:finbertmds/infra-aws:environment:prod-plan` | read `metabase/prod/*` | `ReadOnlyAccess` for the PROD plan job |

`bootstrap/` itself uses local state the first time, then migrates to `metabase/bootstrap/terraform.tfstate`.

## 6. Cost summary

Prices from the AWS Pricing API for Asia Pacific (Tokyo), on-demand, retrieved 2026-12-19, 730 hours a month, USD, before tax and before any credits. Full breakdown and assumptions go into `cost-estimation.md` in Phase 6.

| Unit price (Tokyo) | USD |
|---|---|
| Fargate x86 vCPU-hour / GB-hour | 0.05056 / 0.00553 |
| Fargate ARM vCPU-hour / GB-hour | 0.04045 / 0.00442 |
| RDS PostgreSQL db.t4g.micro Single-AZ / Multi-AZ | 0.025 / 0.050 per hour |
| RDS PostgreSQL db.t4g.medium Single-AZ / Multi-AZ | 0.101 / 0.202 per hour |
| RDS gp3 Single-AZ / Multi-AZ | 0.138 / 0.276 per GB-month |
| RDS backup beyond free allocation | 0.095 per GB-month |
| NAT Gateway hour / GB processed | 0.062 / 0.062 |
| ALB hour / LCU-hour | 0.0243 / 0.008 |
| Public IPv4 in use | 0.005 per hour |
| Interface VPC endpoint per AZ-hour / GB | 0.014 / 0.01 |
| WAF Web ACL / rule / million requests | 5.00 / 1.00 / 0.60 |
| CloudWatch Logs ingestion (Standard) | 0.76 per GB |
| Secrets Manager | 0.40 per secret-month |
| KMS customer key | 1.00 per month |
| ECR storage | 0.10 per GB-month |

### Monthly estimate

| Item | DEV | PROD |
|---|---|---|
| ECS Fargate (x86) | 26.53 (1 task) | 179.93 (2 tasks) |
| RDS instance | 18.25 | 147.46 |
| RDS storage and backup | 2.76 | 18.55 |
| NAT Gateway (hours + data) | 46.50 | 93.62 |
| Public IPv4 (NAT EIPs + ALB) | 10.95 | 14.60 |
| ALB (hours + LCU) | 20.66 | 29.42 |
| WAF | 0 | 13.00 |
| Flow logs, ALB access logs (S3) | 0 | 4.40 |
| Container Insights | 0 | ~10 (estimate) |
| CloudWatch Logs and alarms | 2.62 | 9.60 |
| Secrets, KMS, ECR | 2.70 | 3.20 |
| **Total** | **~131** | **~524** |
| Budget alert | 150 | 600 |

**Combined: about 655 USD a month.** PROD at sustained peak (4 tasks) adds about 180 USD, reaching about 704 and exceeding the 600 budget. The 100% forecast alert would fire in that case, which is the intended signal.

Route 53 hosted zone (0.50/month) is assumed to exist already and is not counted. Data transfer out to users is not counted (first 100 GB/month free across the account).

### NAT Gateway vs VPC interface endpoints

| Option | DEV | PROD |
|---|---|---|
| NAT only (current plan) | 1 NAT: ~48.9 incl. EIP | 2 NAT: ~97.8 incl. EIPs |
| Interface endpoints for `ecr.api`, `ecr.dkr`, `logs`, `secretsmanager` in 2 AZ | +81.76 | +81.76 |
| Endpoints instead of NAT (only if no internet egress is needed) | ~33 more than NAT | ~16 less than NAT |

Metabase still needs outbound internet for SMTP, Slack, map tiles proxy, and any data source outside the VPC, so NAT cannot be removed unless all of those are ruled out. Recommendation: NAT plus the free S3 gateway endpoint; interface endpoints off, available behind `enable_interface_endpoints` if a security requirement asks for private AWS API paths.

### What keeps costing when ECS desired count is 0

NAT Gateway(s) and their EIPs, ALB hours and its public IPv4 addresses, the RDS instance (unless stopped), RDS storage and backups, Secrets Manager secrets, KMS key, WAF Web ACL and rules, CloudWatch log storage and alarms, ECR storage, interface endpoints if enabled. For DEV that is about 105 of the 131 USD.

### DEV off-hours procedure

Schedule: running 09:00–21:00 JST on weekdays (60 of 168 hours).

1. Evening (`scripts/dev-schedule.sh down`, or an EventBridge Scheduler job in DEV only): set ECS desired count to 0, then `rds stop-db-instance` on `metabase-dev-rds`.
2. Morning (`up`): start the RDS instance, wait for `available`, set desired count back to the Terraform value.
3. Terraform ignores `desired_count` drift (`lifecycle.ignore_changes`) so a plan does not fight the schedule. The RDS status is not tracked by Terraform.
4. RDS restarts itself after 7 days stopped; the weekday schedule stops it again each evening.
5. No data is deleted: RDS storage, snapshots, secrets, and ECR stay as they are.

Savings: about 17 USD (Fargate) and 12 USD (RDS instance), so DEV drops to about 102 USD. Removing NAT and ALB overnight would save more but means re-creating them, which changes DNS targets and is not worth it for DEV.

The schedule resources and script check `environment == "dev"` and refuse to run for PROD. PROD has no automatic shutdown.

## 7. Assumptions and open decisions

### Assumptions

1. Single AWS account for both environments at first, with the isolation in section 5.2. The code supports separate accounts by changing `allowed_account_ids`, backend bucket, and bootstrap per account.
2. Metabase **OSS** edition, image `metabase/metabase:v0.66.1` (latest release, published 2026-12-16), copied into ECR by digest.
3. An existing Route 53 public hosted zone holds the hostnames. ACM certificates are issued by Terraform with DNS validation.
4. Access is restricted to office/VPN CIDRs. Public internet access is not expected.
5. GitHub Actions in `finbertmds/infra-aws` with GitHub environments `dev` and `prod`; `prod` has required reviewers.
6. PostgreSQL 17.7 for the application database.
7. CIDRs `10.10.0.0/16` and `10.20.0.0/16` do not collide with anything. Checked only against VPCs in this account in Tokyo (only the default `172.31.0.0/16` exists).
8. Sizing in the environment table is a starting point; PROD capacity is unproven until load tested.

### Decisions needed before implementation

| # | Decision | Default if no answer |
|---|---|---|
| D1 | Separate AWS accounts for DEV and PROD, or one account? | One account, strong isolation |
| D2 | Metabase edition: OSS, Pro, or Enterprise? | OSS |
| D3 | Hostnames and Route 53 zone | Placeholders in examples; must be set before apply |
| D4 | Allowed ingress CIDRs (office, VPN) | Empty list, so the ALB is closed until set |
| D5 | Enterprise networks (VPN, Direct Connect, peering) that the CIDRs must avoid | Assume none |
| D6 | Does Metabase need to reach data sources outside AWS or in other VPCs? | Outbound via NAT only, no peering |
| D7 | Alert and budget email recipients | Placeholders |
| D8 | `README.md` and `CLAUDE.md`: inside `metabase/` or at repo root | Inside `metabase/`, plus one row in root README |
| D9 | x86_64 or ARM64 for Fargate | x86_64 until ARM64 passes DEV smoke test (ARM saves ~18 USD/task-month in PROD) |
| D10 | Security scanners to standardise on (Checkov, Trivy, tflint). None are installed locally. | tflint + Trivy (config scan) + Checkov in CI; local install documented |

## 8. Phases

Each phase ends with `terraform fmt -check`, `terraform validate` on both environments, tflint, and the security scan. No phase creates AWS resources unless marked **apply**.

| Phase | Work | Output |
|---|---|---|
| 0 | Confirm decisions D1–D10. Verify PostgreSQL 17 support and non-root UID for Metabase v0.66.1. | Updated assumptions |
| 1 | `metabase/` skeleton, `.gitignore`, `Makefile`, `versions.tf`, `providers.tf`, `backend.tf`, backend examples | Runs `make validate ENV=dev` with empty modules |
| 2 | Modules: network, log_bucket, kms, ecr, secrets, rds | validate + scans |
| 3 | Modules: alb, waf, ecs_service, monitoring, budget, stack | validate + scans |
| 4 | Environment roots, `guardrails.tf`, complete `terraform.tfvars.example` for both; `check-env-config.sh`; native `terraform test` files with mock providers to prove prod validations reject unsafe values | All tests pass with no AWS calls |
| 5 | `bootstrap/`, GitHub Actions workflows, scripts | shellcheck, YAML parse (actionlint not installed) |
| 6 | Docs: `cost-estimation.md`, `deployment.md`, `security.md`, `README.md`, `CLAUDE.md`, root README row | Review |
| 7 | **apply** bootstrap, then DEV (needs explicit approval) | DEV smoke test |
| 8 | **apply** PROD via pipeline with manual approval (needs explicit approval) | PROD smoke test |

Phases 1 to 6 touch only files in this repository. Phases 7 and 8 create billable resources and each needs a separate go-ahead.

## 9. Makefile

```text
make init     ENV=dev|prod     terraform init -backend-config=backend.hcl
make validate ENV=dev|prod     fmt -check, validate, tflint, check-env-config
make plan     ENV=dev|prod     plan -out=tfplan-$(ENV)
make apply    ENV=dev|prod     apply the saved tfplan-$(ENV); prod asks to type metabase-prod (and destroy-metabase-prod if anything is deleted) and snapshots RDS first
make ecr      ENV=dev|prod     first deploy only: targeted apply of the ECR repository
make scan     ENV=dev|prod     trivy + checkov when installed
make status   ENV=dev|prod     ECS service, task count and image digest, RDS status, ALB target health
make scan     ENV=dev|prod     trivy config + checkov
make destroy  ENV=dev          dev only; prod requires CONFIRM_PROD_DESTROY=metabase-prod and still fails on the destroy guard
```

- `ENV` is checked against `dev prod`; anything else exits with an error before running Terraform.
- PROD `apply` shows the plan summary and asks the operator to type `metabase-prod` before applying.
- `AWS_PROFILE` per environment is read from `environments/$(ENV)/.env` (ignored by git; `.env.example` committed).

## 10. Git ignore

`metabase/.gitignore` uses the list from the requirement exactly, plus `tfplan-*`. `.terraform.lock.hcl` is committed for `bootstrap/`, `environments/dev/`, and `environments/prod/`. The repository's existing `tidb/terraform/*.tfstate` files are outside this scope; they are already committed and are not touched.

## 11. Validation that will be reported at the end of implementation

- `terraform fmt -check -recursive`
- `terraform validate` for `bootstrap`, `dev`, `prod`
- `terraform test` (mock provider) for prod guardrails: Multi-AZ off, deletion protection off, mutable image tag, `0.0.0.0/0` without approval, desired count 1, ECS Exec on, WAF off. Each must fail.
- tflint, Trivy config scan, Checkov, with every suppression listed and justified
- `check-env-config.sh`: every key in both `terraform.tfvars.example` files is declared, and every variable without a default appears in the example
- `terraform plan` against DEV only after Phase 7 approval
