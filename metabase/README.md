# Metabase on AWS (ECS Fargate + RDS PostgreSQL)

Terraform for Metabase OSS in AWS Tokyo (`ap-northeast-1`) with two independent environments, `dev` and `prod`, built from the same modules.

```text
Users (allowlist) → [WAF, prod] → ALB (HTTPS) → ECS Fargate (Metabase, private subnets) → RDS PostgreSQL (isolated subnets)
```

| | DEV | PROD |
|---|---|---|
| ECS | 0.5 vCPU / 2 GB, 1 task | 2 vCPU / 4 GB, 2–4 tasks with autoscaling |
| RDS | db.t4g.micro, Single-AZ | db.t4g.medium, Multi-AZ, deletion protection |
| NAT | 1 | 1 per AZ |
| WAF, flow logs, ALB logs | off | on |
| Estimated cost | ~130 USD/month | ~524 USD/month |
| Budget alert | 150 USD | 600 USD |

Nothing is deployed yet. See [docs/plan.md](docs/plan.md) for status and open items.

## Documents

| Document | Contents |
|---|---|
| [docs/plan.md](docs/plan.md) | Scope, decisions, variable contract, phases, status |
| [docs/architecture.md](docs/architecture.md) | Components, naming, guardrails, local deployment, Metabase validation |
| [docs/cost-estimation.md](docs/cost-estimation.md) | Tokyo pricing, DEV/PROD/combined estimates, NAT vs endpoints, DEV off-hours |
| [docs/deployment.md](docs/deployment.md) | Bootstrap, local setup, first deploy, releases, upgrades, rollback, decommissioning |
| [docs/security.md](docs/security.md) | Network, IAM, secrets, encryption, supply chain |

## Layout

```text
bootstrap/                  optional GitHub OIDC, deploy / prod-plan / break-glass roles
modules/stack/              composes network, log_bucket, kms, ecr, secrets, security_groups, rds, alb, waf, ecs_service, monitoring, budget
environments/dev|prod/      root modules: local backend.tf, terraform.tfvars.example, tests/
environments/prod/guardrails.tf   production-only preconditions and destroy guard
tests/mocks/                mock provider data for offline tests
scripts/                    check-env-config, smoke-test, promote-image, rds-snapshot, dev-schedule
```

## Quick start

Metabase GitHub Actions workflows have been removed. Run checks and deployments locally with the Makefile.

```bash
cp environments/dev/terraform.tfvars.example environments/dev/terraform.tfvars
```

Fill in every value marked `REQUIRED: replace`. The dev example manages application and ACM validation CNAMEs in Cloudflare; export `CLOUDFLARE_API_TOKEN` with DNS edit and zone read access to `finbert.ngo` before planning. See [Cloudflare setup](docs/deployment.md#cloudflare--external-dns). Set `dns_provider = "external"` to keep DNS manual instead. Then:

```bash
make init ENV=dev
```

```bash
make validate ENV=dev
```

```bash
make plan ENV=dev
```

```bash
make apply ENV=dev
```

```bash
make status ENV=dev
```

`ENV` must be `dev` or `prod`. The first deployment needs an image in ECR first: see [docs/deployment.md](docs/deployment.md#5-first-dev-deployment).

State is stored locally in each environment directory:

- DEV: `environments/dev/terraform.tfstate`
- PROD: `environments/prod/terraform.tfstate`

`make init ENV=dev|prod` initializes the local backend; `backend.hcl` and an S3
state bucket are not required. State, backups and local lock files are ignored by
Git. Keep a secure backup of the state when moving to another machine. Local
locking coordinates processes on the same filesystem; it does not provide a
shared lock across separate machines.

### Move an existing S3 state to local

Keep the existing `.terraform/` backend metadata so Terraform can locate the old
state. With AWS credentials that can read the old S3 state, run:

```bash
make init-migrate ENV=dev
```

Review the source and destination, then answer `yes` to copy the state. Repeat
for PROD only if that environment already has remote state. Do not use
`-reconfigure` for migration: it forgets the old backend without copying state.
Afterward, verify with `terraform -chdir=environments/dev state list` and create a
fresh plan before applying. Old saved plans should not be reused after migration.
The previous S3 bucket and state objects are retained; this change does not delete
them.

## Delete the DEV environment

Run these commands from `metabase/`, using the AWS credentials for DEV and, when
`dns_provider = "cloudflare"`, the same `CLOUDFLARE_API_TOKEN` used for deployment.

To preview destruction without deleting resources:

```bash
make plan-destroy ENV=dev
```

To delete the environment:

```bash
make destroy ENV=dev
```

This generates and displays a fresh destruction plan, then asks you to type
`destroy-metabase-dev`. After confirmation, it applies that exact saved plan.
Entering anything else or closing standard input cancels the operation.

**The current DEV settings delete RDS without a final snapshot
(`rds_skip_final_snapshot = true`), so Metabase data is lost.** Export any data you
need before destruction. The command also removes Terraform-managed Cloudflare
application and ACM validation records, and the DEV ECR repository and images.
KMS keys and Secrets Manager secrets enter their configured deletion waiting
periods. The Cloudflare zone/domain and separately managed bootstrap IAM resources are
retained. Any former S3 state bucket is outside environment destruction.

Both commands block `ENV=prod`. Follow the separate
[production decommissioning procedure](docs/deployment.md#12-decommissioning-production)
for production.

## Checks without AWS access

```bash
make validate ENV=prod
```

Runs `terraform fmt -check`, `validate`, the offline tests (mocked providers: 8 dev tests, 19 prod guardrail tests), and `scripts/check-env-config.sh`, which checks that the tfvars samples match `variables.tf` and plan cleanly.

## Requirements

Terraform ≥ 1.11, AWS CLI v2, crane (image promotion). tflint, Trivy and Checkov run locally when installed.
