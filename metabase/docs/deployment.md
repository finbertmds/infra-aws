# Metabase on AWS: Deployment

How to set up, deploy, upgrade, roll back and decommission the `dev` and `prod` environments. Commands run from `metabase/` unless noted.

## 1. Prerequisites

| Tool | Version | Used for |
|---|---|---|
| Terraform | ≥ 1.11 (tested with 1.17.2) | everything |
| AWS CLI | v2 | scripts, `make status` |
| crane | any recent | image copy by digest (`scripts/promote-image.sh`) |
| tflint, trivy, checkov | optional locally, always in CI | `make validate`, `make scan` |
| shellcheck | optional | script lint |

Decide before the first deploy (defaults from [plan.md](plan.md#7-assumptions-and-open-decisions) apply otherwise): hostnames and hosted zone, allowed CIDRs, alarm and budget recipients, owner and cost center tags.

## 2. One-time account setup (bootstrap)

Run once per AWS account with an administrator session.

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # set allowed_account_ids, environments, owner, breakglass_principal_arns
terraform init
terraform apply
```

Outputs:

- `state_bucket`, `state_kms_key_alias`: for `backend.hcl`.
- `deploy_role_arns`: `metabase-dev-deploy`, `metabase-prod-deploy`.
- `prod_plan_role_arn`: read-only role for PROD plans.
- `breakglass_role_arn`: prod decommissioning role (only if principals were given).

Then move the bootstrap state into the bucket it created: uncomment `backend "s3" {}` in `bootstrap/versions.tf`, write a `backend.hcl` with `key = "metabase/bootstrap/terraform.tfstate"`, and run `terraform init -migrate-state -backend-config=backend.hcl`.

Also in the account:

1. Billing → Cost allocation tags → activate `Stack` (budgets filter on it; activation takes up to 24 hours).
2. Confirm the Route 53 public hosted zone for `route53_zone_name` exists.

## 3. GitHub configuration

Create three environments in the repository settings:

| Environment | Protection | Variables |
|---|---|---|
| `dev` | branch `master` | `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION`, `TF_BACKEND_HCL`, `TERRAFORM_TFVARS` |
| `prod-plan` | branch `master` | `AWS_PLAN_ROLE_ARN`, `AWS_REGION`, `TF_BACKEND_HCL`, `TERRAFORM_TFVARS` |
| `prod` | branch `master`, **required reviewers**, prevent self-review | `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION`, `TF_BACKEND_HCL`, `TERRAFORM_TFVARS`, `DEV_ECR_REPOSITORY_URL` |

`TF_BACKEND_HCL` and `TERRAFORM_TFVARS` hold the contents of the git-ignored `backend.hcl` and `terraform.tfvars`. They contain no credentials, which is why they are variables and not secrets. `prod-plan` and `prod` use the same two values.

## 4. Local workflow

```bash
cp environments/dev/backend.hcl.example environments/dev/backend.hcl
cp environments/dev/terraform.tfvars.example environments/dev/terraform.tfvars
cp environments/dev/.env.example environments/dev/.env      # AWS_PROFILE for this environment
```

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

`ENV` accepts only `dev` and `prod`. `make apply` applies the saved plan from `make plan`. For `prod` it asks you to type `metabase-prod`, asks again for `destroy-metabase-prod` if the plan deletes or replaces anything, and takes an RDS snapshot first. There is no `-auto-approve` for prod.

## 5. First DEV deployment

The ECS service needs an image in ECR before it can start, so the first deployment seeds the image.

Pipeline: run **metabase-deploy-dev** manually with `seed_metabase_version = v0.66.1`. It creates the ECR repository with a targeted apply, copies `metabase/metabase:v0.66.1` into it by digest, then plans and applies everything with that image and runs the smoke test. The job summary shows the image reference. Put it into `metabase_image` (and `metabase_version`) in the dev `TERRAFORM_TFVARS` variable so later pushes keep it.

Locally:

```bash
make ecr ENV=dev
```

```bash
scripts/promote-image.sh metabase/metabase:v0.66.1 "$(terraform -chdir=environments/dev output -raw ecr_repository_url)" v0.66.1
```

Put the printed `...@sha256:...` into `metabase_image`, then `make plan ENV=dev` and `make apply ENV=dev`.

After the first apply:

- Each alarm recipient confirms the SNS subscription email.
- Open the URL and finish the Metabase setup wizard (first admin user). Do this promptly: until it is done, anyone who can reach the ALB can claim the admin account. The allowlist limits who that can be.
- Run the smoke test: `scripts/smoke-test.sh https://metabase-dev.example.com v0.66.1`.

## 6. DEV deployments

Every push to `master` that touches `metabase/**` runs **metabase-deploy-dev**: CI checks (fmt, validate, offline tests, config check, shellcheck, tflint, trivy, checkov) → plan → apply → smoke test.

## 7. PROD release

1. Confirm the image digest passed DEV smoke tests (job summary of the DEV run, or `terraform -chdir=environments/dev output -raw metabase_image`).
2. Run **metabase-deploy-prod** with `image_digest = sha256:...` and `metabase_version = v0.66.1`.
3. The workflow checks the inputs and branch, runs CI, then plans with the read-only role. The plan summary shows the version change and any destroy or replace.
4. A reviewer approves the `prod` environment.
5. The deploy job copies the digest from `metabase-dev` to `metabase-prod`, takes an RDS snapshot, applies the **saved** plan, runs the smoke test and publishes the result to the SNS alerts topic.

If state changed between plan and approval, Terraform refuses the stale plan; re-run the workflow.

First PROD deploy: the prod ECR repository does not exist yet, so the job applies first, then copies the image and forces a new ECS deployment. The first apply also issues the certificate and creates the database (about 15–25 minutes for Multi-AZ RDS).

## 8. Metabase version upgrades

1. DEV: run **metabase-deploy-dev** with `seed_metabase_version = vX.Y.Z`. Because the version changes, the plan uses minimum healthy 0% / maximum 100%: old tasks stop before new ones start and run the migrations. Expect a few minutes of downtime.
2. Check DEV: smoke test, log in, open key dashboards, check scheduled subscriptions.
3. Update `metabase_image` / `metabase_version` in the dev `TERRAFORM_TFVARS`.
4. PROD: run **metabase-deploy-prod** with the new digest and version. The workflow detects the version change, snapshots RDS and uses the same stop-then-start deployment. Plan the release for a quiet period.

Never set `ecs_deployment_minimum_healthy_percent = 0` together with `ecs_deployment_maximum_percent = 200`; validation rejects it because it would run two versions at once.

## 9. Rollback

| Situation | Action |
|---|---|
| New tasks fail health checks | The ECS circuit breaker rolls back to the previous task definition automatically. |
| Config change is wrong | Revert the commit or variable and redeploy. |
| Version upgrade is bad and migrations already ran | Metabase does not support downgrading a migrated database. Restore the pre-deploy snapshot to a new instance, point Terraform at it (see below) and deploy the previous digest. |

Restore after a failed upgrade (PROD, break-glass role):

1. Scale the service to 0: `aws ecs update-service --cluster metabase-prod-ecs-cluster --service metabase-prod-ecs-service --desired-count 0`.
2. Rename the current instance (`aws rds modify-db-instance --db-instance-identifier metabase-prod-rds --new-db-instance-identifier metabase-prod-rds-failed --apply-immediately`).
3. Restore the snapshot as `metabase-prod-rds` with the same subnet group, security group, parameter group and KMS key.
4. Run **metabase-deploy-prod** with the previous digest and version. Terraform reconciles any setting the restore did not copy.
5. When the service is healthy, delete `metabase-prod-rds-failed` with the break-glass role after taking a final snapshot.

## 10. Rotating the database password

1. Increase `rds_password_version` in the environment's tfvars.
2. Deploy. Terraform writes a new password to RDS and to `/metabase/{env}/database` in the same apply.
3. Force a new ECS deployment so tasks read the new secret: `aws ecs update-service --cluster metabase-{env}-ecs-cluster --service metabase-{env}-ecs-service --force-new-deployment`. Running tasks lose database access between steps 2 and 3, so do this in a quiet period.

## 11. DEV off-hours

See [cost-estimation.md](cost-estimation.md#8-dev-off-hours-procedure). `scripts/dev-schedule.sh down` and `up`. Never for PROD.

## 12. Decommissioning production

Production is protected at four layers. Remove them in this order, only with a recorded change approval.

1. **Approval**: change ticket that names the data to keep and the retention of the final snapshot.
2. **Final backup**: `scripts/rds-snapshot.sh prod decommission`. Export anything that must outlive the snapshot.
3. **Break-glass session**: assume `metabase-prod-breakglass` with MFA. The deploy role is denied deletions on purpose.
4. **Remove Terraform guards** on a branch and apply them through the normal prod pipeline:
   - set `rds_deletion_protection = false` and `alb_deletion_protection = false` in the prod tfvars (the guardrails refuse this, so the same change must comment out the matching preconditions in `environments/prod/guardrails.tf`);
   - delete the `terraform_data.destroy_guard` resource block.
5. **Destroy** with the break-glass session from a workstation: `terraform -chdir=environments/prod destroy`. RDS writes the final snapshot `metabase-prod-rds-final`. The KMS key and secrets enter their 30-day waiting periods, during which they can be restored.
6. **Clean up** after the waiting period: manual snapshots you no longer need, the log bucket (not force-deleted in prod; empty it first), the `metabase/prod/` state objects.

Keep the final snapshot and its KMS key for as long as the change ticket says. A snapshot encrypted with a deleted key cannot be restored.
