# Metabase on AWS: Architecture

Status: **Implemented as code, not deployed.** Terraform, scripts and workflows exist in this directory. No AWS resources have been created. Deploying DEV and PROD are separate approvals (see [plan.md](plan.md#8-phases)).

Last reviewed: 2026-12-19

## 1. Summary

Metabase OSS runs as a container on ECS Fargate in private subnets behind an internet-facing Application Load Balancer. Its application database is RDS for PostgreSQL in isolated subnets. Two environments, `dev` and `prod`, are separate Terraform root modules that call the same `modules/stack` module. Each has its own VPC, state file, KMS key, secrets, ECR repository, IAM deployment role. Deployments run locally through the Makefile.

The default region is Asia Pacific (Tokyo), `ap-northeast-1`. The region is the `aws_region` input in both environments.

```mermaid
flowchart LR
  U[Allowlisted users] -->|HTTPS 443| WAF[AWS WAF<br/>prod only]
  WAF --> ALB
  U -.->|dev: no WAF| ALB[ALB<br/>public subnets, 2 AZ]
  subgraph VPC["VPC per environment (dev 10.10.0.0/16, prod 10.20.0.0/16)"]
    subgraph pub[Public subnets]
      ALB
      NAT[NAT Gateway<br/>dev: 1, prod: 1 per AZ]
    end
    subgraph app[Private app subnets]
      ECS[ECS Fargate service<br/>Metabase :3000, user 2000]
    end
    subgraph data[Isolated DB subnets, no route out]
      RDS[(RDS PostgreSQL 17.7<br/>application database)]
    end
    S3GW[S3 gateway endpoint]
  end
  ALB -->|HTTP 3000| ECS
  ECS -->|5432 TLS| RDS
  ECS -->|SMTP, Slack, data sources| NAT
  ECS --> S3GW
  SM[Secrets Manager<br/>/metabase/ENV/*] --> ECS
  ECR[(ECR metabase-ENV<br/>immutable)] --> ECS
  ECS --> CW[CloudWatch Logs, alarms, SNS]
  LOCAL[Local Terraform / Makefile] -->|AWS profile| ROLE[Authorized deployment session]
  ROLE --> TF[(Local state<br/>environments/ENV/terraform.tfstate)]
```

## 2. Region

| Setting | Default | Notes |
|---|---|---|
| `aws_region` | `ap-northeast-1` | Configurable per environment. Changing it on an existing environment replaces every regional resource. |
| `timezone` | `Asia/Tokyo` | Sent to the container as `JAVA_TIMEZONE` (the image turns it into `-Duser.timezone`). |

Regional availability, checked 2026-12-19 in the target account:

| Item | Result |
|---|---|
| Availability Zones | 3 available: `ap-northeast-1a` (apne1-az4), `ap-northeast-1c` (apne1-az1), `ap-northeast-1d` (apne1-az2). The design pins `availability_zone_ids = ["apne1-az4", "apne1-az1"]` (ap-northeast-1a and 1c in this account). Zone IDs name the same physical zone in every account, and pinning stops the set from growing or reordering when AWS adds an AZ. Update the IDs when `aws_region` changes. |
| RDS `db.t4g.micro`, `db.t4g.medium`, PostgreSQL 17.7 and 18.1, gp3 | Orderable in all three AZs, Multi-AZ capable |
| PostgreSQL versions offered | 17.7–17.12 and 18.1–18.7 |
| Fargate x86_64 and ARM64, ALB, NAT, WAF, VPC endpoints, Secrets Manager, KMS, ECR, CloudWatch | All priced in Tokyo by the Pricing API |
| Existing VPCs | Only the default VPC `172.31.0.0/16`. No overlap with `10.10.0.0/16` or `10.20.0.0/16`. Company networks (VPN, Direct Connect, peering) are assumed not to collide (decision D5). |

## 3. Environments

| Configuration | DEV | PROD |
|---|---|---|
| AWS Region | ap-northeast-1 | ap-northeast-1 |
| Availability Zones | 2 | 2 |
| VPC CIDR | 10.10.0.0/16 | 10.20.0.0/16 |
| ECS CPU / Memory | 512 / 2048 MB | 2048 / 4096 MB |
| ECS Desired / Min / Max | 1 / 1 / 2 | 2 / 2 / 4 |
| ECS Auto Scaling | Disabled | Enabled (CPU 60%, memory 75%) |
| RDS Instance | db.t4g.micro | db.t4g.medium |
| RDS Multi-AZ | false | true |
| RDS Storage / Max | 20 / 50 GB | 50 / 200 GB |
| RDS Backup Retention | 3 days | 14 days |
| RDS Deletion Protection | false | true |
| RDS Final Snapshot | Skipped by default | Required |
| NAT Gateway | Single | One per AZ |
| VPC Flow Logs | Disabled | Enabled (S3, Parquet, ALL) |
| WAF | Disabled | Enabled |
| ALB Access Logs | Disabled | Enabled (S3) |
| ECS Exec | Enabled | Disabled |
| Container Insights | Disabled | Enabled |
| Log Retention | 7 days | 30 days |
| ECR Image Retention | 10 | 30 |
| Monthly Budget Alert | 150 USD | 600 USD |

The values live in `environments/{env}/terraform.tfvars.example`. They are starting assumptions; section 9 lists what was checked against Metabase and what still needs a load test.

### 3.1 Isolation

Default (decision D1): one AWS account, both environments, strong isolation. The same code supports separate accounts by running `bootstrap/` once per account with `environments = ["dev"]` or `["prod"]`.

| Concern | Single account (current) | Separate accounts |
|---|---|---|
| State | Separate local files: `environments/dev/terraform.tfstate` and `environments/prod/terraform.tfstate`; local filesystem locking | Same local files, using each account's authorized AWS profile |
| Deployment role | `metabase-dev-deploy`, `metabase-prod-deploy`, each trusted only by its GitHub environment | Same names, one per account |
| Cross-environment access | Explicit deny on ARNs containing the other environment's prefix, on the other environment's secret path and state key, and on EC2 resources tagged with the other environment | Account boundary |
| Network | Separate VPCs, no peering, non-overlapping CIDRs | Same |
| Encryption | One KMS key per environment (`alias/metabase-{env}`) | Same |
| Accidental wrong account | `allowed_account_ids` on the provider | Same |

Terraform workspaces are not used.

## 4. Code layout

```text
metabase/
├── bootstrap/            optional GitHub OIDC provider, deploy / prod-plan / break-glass roles
├── modules/
│   ├── stack/            composes every module below; the only module the environments call
│   ├── network/          VPC, 3 tiers x 2 AZ, NAT, S3 gateway endpoint, optional interface endpoints, flow logs
│   ├── log_bucket/       S3 for ALB access logs and flow logs (only when either is on)
│   ├── kms/              environment CMK
│   ├── ecr/              immutable repository + lifecycle
│   ├── secrets/          /metabase/{env}/database and /metabase/{env}/encryption-key
│   ├── security_groups/  ALB, app and DB security groups
│   ├── rds/              PostgreSQL + write-only password + prod preconditions
│   ├── alb/              ALB, listeners, target group, ACM, Route 53 records
│   ├── waf/              regional web ACL + logging
│   ├── ecs_service/      cluster, task definition, service, IAM, autoscaling, logs
│   ├── monitoring/       SNS topic, alarms, dashboard
│   └── budget/           AWS Budgets
├── environments/{dev,prod}/   thin roots: provider, backend, variables, one module call
├── tests/mocks/          mock provider data for offline terraform test
└── scripts/              config check, smoke test, image promotion, snapshots, DEV schedule
```

`environments/dev/variables.tf` and `environments/prod/variables.tf` are identical; `scripts/check-env-config.sh` fails validation if they drift. The roots differ only in `main.tf`'s `root_environment` and in `environments/prod/guardrails.tf`.

## 5. Components

### 5.1 Network

- One VPC per environment with DNS support. Subnets use 4 extra bits on the VPC CIDR (`/20` from a `/16`): public `0..n-1`, app `4..`, DB `8..`.
- `public`: ALB and NAT. `map_public_ip_on_launch = false`.
- `private-app`: ECS tasks, default route to NAT (`single` shares NAT 0; `per_az` uses the AZ's own NAT).
- `private-db`: RDS, no route outside the VPC.
- S3 gateway endpoint on the app route tables (free; ECR layers come from S3).
- Interface endpoints (`ecr.api`, `ecr.dkr`, `logs`, `secretsmanager`) only when `enable_interface_endpoints = true`.
- Flow logs to S3 in Parquet with hourly Hive partitions when enabled.
- The VPC default security group is taken over by Terraform and left without rules.
- Output `nat_public_ips` lists the egress IPs to allowlist at external data sources.

### 5.2 Load balancer, TLS and DNS

- Internet-facing ALB, `drop_invalid_header_fields`, `desync_mitigation_mode = strictest`, idle timeout 300 s (long queries).
- HTTPS listener with `ELBSecurityPolicy-TLS13-1-2-2021-06` (validation only accepts TLS 1.3 policies). HTTP listener returns 301 to HTTPS.
- Target group: IP targets, port 3000, `GET /api/health` = 200, interval 30 s, 2 healthy / 5 unhealthy, deregistration 60 s.
- Unless `acm_certificate_arn` is given, ACM issues a DNS-validated certificate. With `dns_provider = "route53"`, the existing `route53_zone_name` hosts the validation CNAME and application alias A record. With `dns_provider = "cloudflare"`, Terraform creates both the application CNAME and validation CNAME for a Terraform-issued certificate in `cloudflare_zone_name` using a token from `CLOUDFLARE_API_TOKEN`. ACM validation waits for the Cloudflare record before the HTTPS listener is created. With `dns_provider = "external"`, create both exported records manually. Neither mode needs Route 53. See deployment.md for certificate bootstrap.
- Ingress: the ALB security group allows 80 and 443 only from `alb_ingress_cidrs`. An empty list creates no rule. `0.0.0.0/0` is rejected unless `allow_public_ingress = true` and `public_ingress_approval_ref` is set.
- Access logs to `s3://metabase-{env}-logs-{account}-{region}/alb/` when enabled (SSE-S3, which is what ALB log delivery supports).

### 5.3 WAF (prod)

Regional web ACL on the ALB:

1. Rate limit per IP (`waf_rate_limit` per 5 minutes, block).
2. `AWSManagedRulesAmazonIpReputationList`.
3. `AWSManagedRulesKnownBadInputsRuleSet`.
4. `AWSManagedRulesCommonRuleSet`, with `SizeRestrictions_BODY` set to count because Metabase native queries and dashboard saves can exceed 8 KB.

Logs go to CloudWatch Logs `aws-waf-logs-metabase-{env}` (KMS-encrypted) with `authorization` and `cookie` headers redacted.

### 5.4 ECS Fargate

- Cluster `metabase-{env}-ecs-cluster` (FARGATE capacity provider), service `metabase-{env}-ecs-service`, task family `metabase-{env}-metabase`.
- Image by digest in prod (precondition and guardrail). Tags are accepted in dev but `:latest` is rejected everywhere.
- The container runs as `2000:2000`. The image's `run_metabase.sh` starts Java directly when it is not root, and `/plugins` is world-writable, so this works without the root-then-`su` path. Checked in the v0.66.1 image sources.
- `initProcessEnabled` (needed for ECS Exec), `stopTimeout` 60 s.
- Private subnets only, `assign_public_ip = false` (not a variable).
- Deployment circuit breaker with rollback. Rolling config changes use 100% / 200%; version upgrades use 0% / 100% (section 9.2).
- `desired_count` is ignored after creation (`lifecycle.ignore_changes`). Autoscaling (prod) or `scripts/dev-schedule.sh` (dev) own the running count.
- Autoscaling (prod): target tracking on average CPU 60% and memory 75%, scale-in cooldown 600 s, scale-out 120 s.
- Logs: `/ecs/metabase-{env}`, KMS-encrypted, `log_retention_days`.
- IAM: execution role reads only the two Metabase secrets and decrypts with the environment key. Task role has no permissions except ECS Exec channels when enabled.

Container environment:

| Variable | Source |
|---|---|
| `MB_DB_TYPE`, `MB_DB_HOST`, `MB_DB_PORT`, `MB_DB_DBNAME` | Terraform (RDS outputs) |
| `MB_DB_USER`, `MB_DB_PASS` | `/metabase/{env}/database` JSON keys `username`, `password` |
| `MB_ENCRYPTION_SECRET_KEY` | `/metabase/{env}/encryption-key` |
| `MB_SITE_URL` | `https://{metabase_hostname}` |
| `MB_JETTY_PORT` | `3000` |
| `MB_APPLICATION_DB_MAX_CONNECTION_POOL_SIZE` | `metabase_app_db_pool_size` (15) |
| `MB_CHECK_FOR_UPDATES`, `MB_ANON_TRACKING_ENABLED` | `false` |
| `JAVA_TIMEZONE` | `timezone` |
| `JAVA_OPTS` | `-XX:MaxRAMPercentage={metabase_java_max_ram_percentage}` (the image adds `-XX:+CrashOnOutOfMemoryError`) |
| others | `metabase_extra_environment`; names with `PASS`, `SECRET`, `TOKEN`, `KEY` or `MB_DB_*` are rejected |

### 5.5 Application database

- `metabase-{env}-rds`, PostgreSQL `rds_engine_version` (17.7), gp3, storage autoscaling to `rds_max_allocated_storage`, encrypted with the environment key.
- Isolated subnets, `publicly_accessible = false`, security group allows 5432 only from the task security group.
- Parameter group `postgres17` with `rds.force_ssl = 1` and `log_min_duration_statement = 2000`. The Metabase image ships the RDS CA bundle in its Java trust store.
- The master login is `metabase`, and Metabase uses it. The instance holds only the Metabase application schema, so a separate role would add a bootstrap step without reducing what the credential can reach. Change from the draft plan, which proposed a separate role.
- The password is generated by an `ephemeral "random_password"` and written with the write-only arguments `password_wo` (RDS) and `secret_string_wo` (Secrets Manager) in the same apply. It is never in state or in a saved plan. `rds_password_version` rotates it.
- Backups: retention per environment, window 02:00–03:00 JST, maintenance Monday 03:30–04:30 JST. `auto_minor_version_upgrade = false`, `allow_major_version_upgrade = false`, `apply_immediately = false`.
- Performance Insights on (7-day free retention, KMS-encrypted).
- PostgreSQL and upgrade logs exported to `/aws/rds/instance/metabase-{env}-rds/*`. Terraform creates these log groups first, with `log_retention_days` and the environment key; otherwise RDS would create them with no expiry.
- Enhanced Monitoring by `rds_monitoring_interval`: 60 s in prod, off in dev.
- IAM database authentication enabled (Metabase still uses its password; IAM auth is available for operators).
- Prod: Multi-AZ, deletion protection, final snapshot `metabase-prod-rds-final`, automated backups kept after deletion.

### 5.6 Secrets

| Path | Contents | Written by |
|---|---|---|
| `/metabase/{env}/database` | `{"username","password"}` | rds module, write-only |
| `/metabase/{env}/encryption-key` | 64 random alphanumerics | secrets module, write-only |

Each environment has its own values; every replica in an environment reads the same encryption key. Recovery window 7 days in dev, 30 in prod. The encryption key has no automatic rotation; see [security.md](security.md#encryption-key-rotation).

### 5.7 ECR and image flow

- `metabase-dev` and `metabase-prod`, `IMMUTABLE` tags, scan on push, KMS encryption, keep the last 10 / 30 images. `force_delete` only in dev.
- Seed DEV: `scripts/promote-image.sh` copies `metabase/metabase:v0.66.1` into `metabase-dev` with `crane copy` (digest preserved).
- Promote to PROD: `scripts/promote-image.sh` takes the digest that passed DEV smoke tests and copies it from `metabase-dev` to `metabase-prod`. No build, no Docker Hub pull.

### 5.8 Monitoring

SNS topic `metabase-{env}-alerts` (KMS), email subscriptions from `alarm_email_addresses`. Alarms (5-minute periods):

| Alarm | Condition |
|---|---|
| `alb-5xx` | target 5xx > `alarm_5xx_threshold` |
| `alb-latency-p95` | p95 > 10 s for 15 min |
| `healthy-hosts-low` | healthy targets < max(1, `ecs_min_capacity`) for 10 min |
| `ecs-cpu-high`, `ecs-memory-high` | > 85% for 15 min |
| `rds-cpu-high` | > 80% for 15 min |
| `rds-storage-low` | free storage < 5 GiB |
| `rds-memory-low` | freeable memory < 128 MiB for 15 min |
| `rds-connections-high` | > 90% of `ecs_max_capacity` x pool size |

Dashboard `metabase-{env}`. The DEV off-hours script disables alarm actions while DEV is down.

### 5.9 Budget

AWS Budgets `metabase-{env}-monthly`, filtered on the `Stack` tag (`metabase-{env}`) that the provider adds to every resource. Emails at 80% actual, 100% actual and 100% forecast. The `Stack` tag must be activated as a cost allocation tag in Billing before the budget sees any cost.

## 6. Naming

Pattern `{project_name}-{environment}-{resource_type}`, built from `name_prefix = "${project_name}-${environment}"`.

| Resource | DEV | PROD | Limit |
|---|---|---|---|
| VPC | `metabase-dev-vpc` | `metabase-prod-vpc` | tag |
| ECS cluster | `metabase-dev-ecs-cluster` | `metabase-prod-ecs-cluster` | 255 |
| ECS service | `metabase-dev-ecs-service` | `metabase-prod-ecs-service` | 255 |
| RDS | `metabase-dev-rds` | `metabase-prod-rds` | 63 |
| ALB | `metabase-dev-alb` | `metabase-prod-alb` | **32** |
| Target group | `metabase-dev-tg` | `metabase-prod-tg` | **32** |
| ECR | `metabase-dev` | `metabase-prod` | 256 |
| Secrets | `/metabase/dev/database`, `/metabase/dev/encryption-key` | `/metabase/prod/...` | 512 |
| KMS alias | `alias/metabase-dev` | `alias/metabase-prod` | 256 |
| Log bucket | `metabase-dev-logs-{account}-{region}` | `metabase-prod-logs-...` | 63 |

`project_name` is limited to 16 characters, so `{project_name}-prod-alb` stays within 32. Every resource is tagged `Project`, `Environment`, `Stack`, `ManagedBy`, `Owner`, `CostCenter` and `additional_tags`.

## 7. Production guardrails

| Requirement | Enforcement |
|---|---|
| RDS Multi-AZ, deletion protection, final snapshot, backups ≥ 7 days | `guardrails.tf` preconditions + rds module preconditions |
| RDS storage encryption | Always on; not a variable |
| HTTPS | HTTPS listener always created; HTTP only redirects; TLS 1.3 policy required |
| Private ECS tasks and RDS | `assign_public_ip = false`, `publicly_accessible = false`, isolated DB subnets; not variables |
| Approved immutable image | Digest in `metabase-prod` ECR (guardrail + ecs module precondition); ECR `IMMUTABLE`; promoted from dev by digest |
| Environment-specific secrets | Paths derived from `environment`; root rejects a mismatched `environment` |
| Manual approval | Review the saved plan locally; `make apply ENV=prod` needs typed confirmation |
| Restricted network | Prod rejects an empty allowlist; `0.0.0.0/0` needs flag + approval reference (all environments); WAF required |
| ≥ 2 tasks | `ecs_desired_count` and `ecs_min_capacity` ≥ 2 |
| ECS Exec off, flow logs, ALB logs, per-AZ NAT, 30-day KMS/secret windows, alarm recipients, pre-deploy snapshot | Guardrail preconditions |
| Accidental destruction | `terraform_data.destroy_guard` with `prevent_destroy`; RDS and ALB deletion protection; prod deploy role denied `rds:DeleteDBInstance`, `rds:DeleteDBSnapshot`, `kms:ScheduleKeyDeletion`, `kms:DisableKey`, `secretsmanager:DeleteSecret`, `ecr:DeleteRepository`, `s3:DeleteBucket`, `wafv2:DeleteWebACL`; `make destroy ENV=prod` refuses |

Guardrails run at plan time and are covered by 19 offline tests in `environments/prod/tests/guardrails.tftest.hcl`. Decommissioning steps are in [deployment.md](deployment.md#12-decommissioning-production).

## 8. Local checks and deployment

Metabase GitHub Actions workflows have been removed. Run `make validate ENV=dev|prod`
and `make scan ENV=dev|prod` locally, then review `make plan ENV=dev|prod` before
`make apply ENV=dev|prod`. Use `scripts/promote-image.sh` for image promotion and
`scripts/smoke-test.sh` after deployment. See [deployment.md](deployment.md).

Terraform rejects a saved plan if state changes after planning. The bootstrap
OIDC roles remain defined; they are not used by any current workflow.

## 9. Metabase validation

Checked against Metabase v0.66.1 (latest OSS release, 2026-12-16).

### 9.1 Multiple instances

Metabase supports several instances of the same version on one application database with no extra configuration. Sessions are stored in the application database, so no sticky sessions. Requirements and how they are met:

- External PostgreSQL application database: RDS.
- Same `MB_ENCRYPTION_SECRET_KEY` on every replica: one secret per environment.
- Same version on every replica: one image digest per task definition; upgrades never overlap versions (9.2).
- Scheduled jobs (alerts, subscriptions, sync) use Quartz in clustered mode on the application database, so each job runs once.

PROD 2–4 tasks is compatible with OSS.

### 9.2 Upgrades and migrations

Metabase migrates the application database at startup and holds a migration lock. Old and new versions must not run together. When upgrading `metabase_version`, the operator:

1. Ensures a pre-deploy RDS snapshot is taken (`make apply ENV=prod` or `scripts/rds-snapshot.sh`).
2. Plans with `ecs_deployment_minimum_healthy_percent = 0` and `ecs_deployment_maximum_percent = 100`, so ECS stops old tasks before starting new ones. New tasks that start together wait on the migration lock.
3. Applies, then smoke-tests `/api/health` and the reported version.

This causes a short outage during version upgrades (startup plus migrations, a few minutes). Config-only changes keep the rolling 100% / 200% deployment. Validation rejects `0 / 200`, which would overlap versions. Rollback to an older Metabase version is not supported by Metabase after migrations; recovery is a snapshot restore (deployment.md).

### 9.3 Memory and CPU

- Heap is 75% of task memory: about 1.5 GB in DEV, 3 GB in PROD.
- 0.5 vCPU in DEV makes startup slow. On the initial deployment, Metabase returned 503 during startup and ECS scheduled a replacement before ALB recovered. The dev tfvars now allow a 900 s health-check grace period; the ALB still requires HTTP 200 at `/api/health`. If startup remains too slow, raise `ecs_cpu` to 1024 (valid with 2048 MB).
- Both CPU/memory pairs are valid Fargate sizes; validation rejects invalid pairs.

### 9.4 Connections

Per-task application DB pool 15. PROD worst case 4 x 15 = 60 against roughly 400 allowed on `db.t4g.medium`. DEV worst case 2 x 15 = 30 against roughly 80 on `db.t4g.micro`. The `rds-connections-high` alarm fires at 90% of the computed worst case.

### 9.5 Still to verify after deployment

| Item | How |
|---|---|
| PostgreSQL 18 as application database | Stay on 17.7 until Metabase documents 18 for the application DB |
| ARM64 | DEV smoke test with `ecs_cpu_architecture = "ARM64"` |
| PROD capacity | Load test with expected users and dashboards |
| DEV startup time on 0.5 vCPU | Watch the first DEV deploy |
