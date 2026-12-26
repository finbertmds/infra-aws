# Metabase on AWS: Security

Security controls of the Metabase deployment, what they protect against, and what is left to operators.

## 1. Network

| Control | Detail |
|---|---|
| Ingress allowlist | ALB security group allows 80/443 only from `alb_ingress_cidrs`. Empty list = no rule = unreachable. |
| Public access | `0.0.0.0/0` is rejected in both environments unless `allow_public_ingress = true` and `public_ingress_approval_ref` names an approved change. PROD also rejects an empty allowlist. |
| TLS | HTTPS only; HTTP redirects with 301. Policy must be `ELBSecurityPolicy-TLS13-*` (default `TLS13-1-2-2021-06`: TLS 1.3 and 1.2). |
| Header hygiene | `drop_invalid_header_fields`, desync mitigation `strictest`. |
| WAF (prod) | Per-IP rate limit, AWS IP reputation list, known bad inputs, common rule set (body size rule in count mode for Metabase payloads). |
| Private tasks | ECS tasks in private subnets, no public IP. Only the ALB security group can reach port 3000. |
| Isolated database | RDS in subnets without any route outside the VPC, not publicly accessible, port 5432 only from the task security group, `rds.force_ssl = 1`. |
| Egress | Tasks may reach any address through NAT (data sources, SMTP, Slack). Narrow `app_all` in `modules/security_groups` once the data sources are known. NAT IPs are an output for allowlisting at the data source side. |
| Default security group | Managed by Terraform with no rules. |
| Flow logs (prod) | All traffic, S3, Parquet. |

## 2. Identity and access

| Principal | Can do | Cannot do |
|---|---|---|
| `metabase-dev-deploy` (GitHub `dev` environment only) | Manage dev infrastructure | Touch ARNs containing `metabase-prod`, `/metabase/prod/*` secrets, EC2 resources tagged `Environment=prod` (explicit deny) |
| `metabase-prod-plan` (GitHub `prod-plan` environment only) | `ReadOnlyAccess` | Write anything; read secret values (`ReadOnlyAccess` does not include `secretsmanager:GetSecretValue`) |
| `metabase-prod-deploy` (GitHub `prod` environment, after reviewer approval) | Manage prod infrastructure; pull images from `metabase-dev` | Dev resources (explicit deny); `rds:DeleteDBInstance`, `rds:DeleteDBSnapshot`, `kms:ScheduleKeyDeletion`, `kms:DisableKey`, `secretsmanager:DeleteSecret`, `ecr:DeleteRepository`, `s3:DeleteBucket`, `wafv2:DeleteWebACL` |
| `metabase-prod-breakglass` | Administrator, MFA required, 1-hour sessions | Use from CI (no OIDC trust) |
| ECS execution role | Pull images, write logs, read the two Metabase secrets, decrypt with the environment key | Anything else |
| ECS task role | ECS Exec channels when `enable_ecs_exec` (dev) | Any AWS API otherwise |

Bootstrap defines only optional OIDC/IAM resources; it creates no state bucket or state KMS key, and the roles have no state-specific grants. Existing state storage is relinquished without deletion through `removed.tf`. No current workflow uses the OIDC roles. OIDC trust is pinned to `aud = sts.amazonaws.com` and `sub = repo:finbertmds/infra-aws:environment:<name>`. A workflow job without the matching GitHub environment cannot assume the role, and any future workflow using the `prod` environment should require reviewers.

Known limits of the single-account layout:

- The deploy roles use service-wide actions (for example `ec2:*`, `rds:*`) with name- and tag-based denies for the other environment. Resources whose ARNs do not contain the environment name and that do not support resource tags (some ACM and Route 53 operations) are not separated. Separate accounts remove this gap.
- Route 53 record changes are allowed in every hosted zone of the account.

## 3. Secrets

| Secret | Path | Notes |
|---|---|---|
| Application DB login | `/metabase/{env}/database` (`username`, `password`) | Generated during apply, written with write-only arguments to RDS and Secrets Manager. Not in state, not in saved plans, not in tfvars. |
| Metabase encryption key | `/metabase/{env}/encryption-key` | 64 random characters. Encrypts database connection details and other settings in the application DB. Same key on every replica of an environment; different key per environment. |

- Both secrets are encrypted with the environment KMS key. Only the ECS execution role of that environment can read them.
- Recovery windows: 7 days (dev), 30 days (prod).
- The tfvars samples contain no credentials. `metabase_extra_environment` rejects names containing `PASS`, `SECRET`, `TOKEN` or `KEY`; put any further secret (SMTP password, Pro license token) in Secrets Manager and add it to the task definition `secrets` list.
- `scripts/check-env-config.sh` fails if a tfvars sample looks like it holds a credential.

### Encryption key rotation

Terraform never regenerates the key (the root modules expose no input for it), because Metabase could no longer read settings encrypted with the old key. Rotate it only with this procedure:

1. Snapshot RDS.
2. Scale the service to 0.
3. Run one task (ECS Exec in dev, or a one-off `run-task` with the same task definition) with `MB_ENCRYPTION_SECRET_KEY` set to the current key and run `java -jar /app/metabase.jar rotate-encryption-key <new-key>`.
4. Write `<new-key>` to `/metabase/{env}/encryption-key` (`aws secretsmanager put-secret-value`).
5. Scale the service back up and verify database connections still work.

## 4. Encryption at rest

| Data | Key |
|---|---|
| RDS storage, automated backups, snapshots, Performance Insights | Environment CMK (`alias/metabase-{env}`), yearly rotation |
| Secrets Manager | Environment CMK |
| CloudWatch Logs (containers, WAF) | Environment CMK |
| SNS alerts topic | Environment CMK |
| ECR images | Environment CMK |
| ALB access logs and flow logs bucket | SSE-S3 (ALB log delivery requirement), TLS-only bucket policy, public access blocked, bucket owner enforced |
| Terraform state | Local files per environment, excluded from Git; protect with filesystem permissions and secure backups. Local backend does not encrypt state or coordinate locks across machines. |

## 5. Application

- Metabase image pinned by digest in PROD, copied from DEV by digest; ECR tags are immutable and scanned on push.
- The container runs as UID/GID 2000, not root.
- Update checks and anonymous tracking are disabled.
- First-run setup: until the first admin is created, anyone who can reach the ALB can complete setup. Finish setup immediately after the first deploy; the allowlist limits exposure.
- Recommended in Metabase after setup: SSO (Google/LDAP in OSS; SAML/JWT need Pro), session timeout, disable public sharing and embedding unless needed, least-privilege database users for each data source.

## 6. Logging and detection

- Container logs, WAF logs (authorization and cookie headers redacted), ALB access logs, VPC flow logs (prod).
- Alarms to SNS for 5xx, latency, unhealthy targets, resource pressure (see architecture.md 5.8).
- Not included and recommended at the account level: CloudTrail (organization trail), GuardDuty, Security Hub, an alert on `AssumeRole` of `metabase-prod-breakglass`.

## 7. Supply chain and local checks

- Metabase GitHub Actions workflows have been removed; no CI or deployment job runs automatically.
- Run `make validate ENV=dev|prod` for formatting, validation, offline tests and configuration checks; run shellcheck separately for script changes.
- Run `make scan ENV=dev|prod` for Trivy and Checkov when installed; tflint runs through `make validate` when installed.
- Provider versions are locked by committed `.terraform.lock.hcl` files with linux_amd64, darwin_arm64 and darwin_amd64 hashes.
- Scanner suppressions are inline comments on the resource they apply to (`#checkov:skip=` / `#trivy:ignore:`), each with a reason. `.checkov.yaml` and `.trivyignore` hold no global skips.

### Scan results (2026-12-19)

| Tool | Version | Result |
|---|---|---|
| tflint + AWS ruleset | 0.66.0 / 0.50.0 | 0 issues in bootstrap, both environments and all 13 modules |
| Trivy config | 0.77.0 | 0 HIGH/CRITICAL after 2 justified ignores. Remaining LOW/MEDIUM are dev settings that prod turns on (Container Insights, RDS deletion protection, flow logs) and no S3 access logging on the log and state buckets |
| Checkov | 3.4.15 | 251 passed, 0 failed, 15 skipped with reasons |

Accepted findings:

| ID | Where | Reason |
|---|---|---|
| Trivy AWS-0053 | `modules/alb` | Internet-facing ALB by design; reachable only from `alb_ingress_cidrs`, WAF in prod |
| Trivy AWS-0104 | `modules/security_groups` `app_all` | Metabase reaches data sources, SMTP and Slack on unknown hosts and ports; narrow when known |
| CKV_AWS_226 | `modules/rds` | Minor upgrades are planned changes, not automatic |
| CKV_AWS_65 | `modules/ecs_service` | Container Insights on in prod, off in dev for cost |
| CKV_AWS_109, 111, 356 | `modules/kms` key policy | `"*"` in a key policy means this key; standard root statement |
| CKV_AWS_107, 108, 109, 111, 356 | `bootstrap` deploy policy | Terraform deployer for the whole stack, limited by explicit denies (section 2 limits) |

Fixed because of the scans: RDS log exports with managed log groups, RDS Enhanced Monitoring in prod, RDS IAM authentication, multipart-upload expiry on the state bucket, and AZs pinned by zone ID.

## 8. Production safety summary

See [architecture.md section 7](architecture.md#7-production-guardrails) for every guardrail and how it is enforced, and [deployment.md section 12](deployment.md#12-decommissioning-production) for the decommissioning procedure.
