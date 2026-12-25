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
bootstrap/                  state bucket, GitHub OIDC, deploy / prod-plan / break-glass roles (once per account)
modules/stack/              composes network, log_bucket, kms, ecr, secrets, security_groups, rds, alb, waf, ecs_service, monitoring, budget
environments/dev|prod/      root modules: backend.hcl.example, terraform.tfvars.example, tests/
environments/prod/guardrails.tf   production-only preconditions and destroy guard
tests/mocks/                mock provider data for offline tests
scripts/                    check-env-config, smoke-test, promote-image, rds-snapshot, dev-schedule
```

## Quick start

Metabase GitHub Actions workflows have been removed. Run checks and deployments locally with the Makefile.

```bash
cp environments/dev/backend.hcl.example environments/dev/backend.hcl
```

```bash
cp environments/dev/terraform.tfvars.example environments/dev/terraform.tfvars
```

Fill in every value marked `REQUIRED: replace`, then:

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

State is initialised with partial backend configuration:

```bash
terraform init -backend-config=backend.hcl
```

State keys are `metabase/dev/terraform.tfstate` and `metabase/prod/terraform.tfstate` in an encrypted, versioned S3 bucket with native lock files (`use_lockfile = true`).

## Checks without AWS access

```bash
make validate ENV=prod
```

Runs `terraform fmt -check`, `validate`, the offline tests (mocked providers: 8 dev tests, 19 prod guardrail tests), and `scripts/check-env-config.sh`, which checks that the tfvars samples match `variables.tf` and plan cleanly.

## Requirements

Terraform ≥ 1.11, AWS CLI v2, crane (image promotion). tflint, Trivy and Checkov run locally when installed.
