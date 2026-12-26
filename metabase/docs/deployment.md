# Metabase on AWS: Deployment

How to set up, deploy, upgrade, roll back and decommission the `dev` and `prod` environments. Commands run from `metabase/` unless noted.

## 1. Prerequisites

| Tool | Version | Used for |
|---|---|---|
| Terraform | ≥ 1.11 (tested with 1.17.2) | everything |
| AWS CLI | v2 | scripts, `make status` |
| crane | any recent | image copy by digest (`scripts/promote-image.sh`) |
| tflint, trivy, checkov | optional locally | `make validate`, `make scan` |
| shellcheck | optional | script lint |

On macOS, install the image promotion tool with `brew install crane`, then verify with `crane version`.

Decide before the first deploy (defaults from [plan.md](plan.md#7-assumptions-and-open-decisions) apply otherwise): hostnames and hosted zone, allowed CIDRs, alarm and budget recipients, owner and cost center tags.

## 2. Optional account setup (bootstrap)

Environment state is local. Bootstrap creates only the optional GitHub OIDC
provider and deployment, read-only plan and break-glass IAM roles. It creates no
state bucket or state encryption key. Use an existing authorized AWS profile when
these optional IAM resources are not needed.

If those optional resources are needed, run once per account with an administrator session.

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars   # set allowed_account_ids, environments, owner, breakglass_principal_arns
terraform init
terraform apply
```

Outputs:

- `deploy_role_arns`: `metabase-dev-deploy`, `metabase-prod-deploy`.
- `prod_plan_role_arn`: read-only role for PROD plans.
- `breakglass_role_arn`: prod decommissioning role (only if principals were given).

The bootstrap stack also keeps its state locally. Do not migrate it into S3 for this workflow.

For accounts bootstrapped with the old version, `removed.tf` relinquishes the old
state bucket, bucket settings and state KMS key with `destroy = false` on the next
bootstrap apply. Those AWS resources and their encrypted state backups are
preserved; a fresh bootstrap does not create them. The deploy roles lose the
state-specific S3/KMS grants, and the plan role's `read-state` inline policy is
removed. Review the bootstrap plan separately before applying it. Any eventual
cleanup of the old bucket and key is a separate operation after archiving the
state backups.


Also in the account:

1. Billing → Cost allocation tags → activate `Stack` (budgets filter on it; activation takes up to 24 hours).
2. For `dns_provider = "route53"`, confirm the public hosted zone for `route53_zone_name` exists. For Cloudflare, use the external DNS steps below.

## 3. Deployment credentials

Metabase has no GitHub Actions workflows. Run validation, image promotion and
Terraform deployments locally using an AWS profile authorized for the target
environment. Set `AWS_PROFILE` in your shell or in the environment's `.env` file
for Makefile commands; export it in your shell when invoking scripts or Terraform
directly. The bootstrap OIDC roles remain defined, but no workflow uses them.

## 4. Local workflow

DEV and PROD use local state files at `environments/dev/terraform.tfstate` and
`environments/prod/terraform.tfstate`. No `backend.hcl` is needed. For a directory
previously initialized with S3, first run `make init-migrate ENV=dev` (or `prod`)
and confirm the state copy while retaining its `.terraform/` metadata. See the
[local state migration procedure](../README.md#move-an-existing-s3-state-to-local).
Keep a secure backup of state when changing machines.


```bash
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

Run `make validate ENV=dev`, `make scan ENV=dev`, `make plan ENV=dev` and `make apply ENV=dev`, then run `scripts/smoke-test.sh` with the deployed URL and version. Pushing a commit does not deploy Metabase.

## 7. PROD release

1. Confirm the image digest passed DEV smoke tests (`terraform -chdir=environments/dev output -raw metabase_image`).
2. For the first PROD deployment, create its ECR repository with `make ecr ENV=prod`.
3. Use `scripts/promote-image.sh <dev-repo>@sha256:<digest> <prod-repo> <version>` to copy the tested image to PROD ECR.
4. Set the resulting `metabase_image` and `metabase_version` in `environments/prod/terraform.tfvars`.
5. Run `make validate ENV=prod`, `make scan ENV=prod` and `make plan ENV=prod`. Review the saved plan before running `make apply ENV=prod`; the Makefile requests typed confirmation and takes the configured pre-deploy snapshot when a database already exists.
6. Run `scripts/smoke-test.sh` with the PROD URL and version.

If state changes after planning, generate and review a new plan before applying.
For manually managed external DNS, complete the ACM validation steps below before the full apply. Cloudflare mode creates validation records automatically.

## 8. Metabase version upgrades

1. Seed the new DEV image with `scripts/promote-image.sh` and update `metabase_image` / `metabase_version` in the dev tfvars.
2. Set `ecs_deployment_minimum_healthy_percent = 0` and `ecs_deployment_maximum_percent = 100` for the upgrade, then validate, plan and apply DEV. These values stop old tasks before new ones start and run migrations. Expect a few minutes of downtime.
3. Check DEV: smoke test, log in, open key dashboards and check scheduled subscriptions.
4. Promote the tested digest to PROD and update the prod tfvars, including the same 0 / 100 deployment settings. Review and apply the PROD plan during a quiet period; `make apply ENV=prod` takes the configured pre-deploy snapshot.
5. After a successful upgrade, restore 100 / 200 in the tfvars for subsequent rolling configuration deployments.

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
4. Set the previous digest and version in the prod tfvars, then review a fresh plan and run `make apply ENV=prod`. Terraform reconciles any setting the restore did not copy.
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
4. **Remove Terraform guards** on a branch and review and apply them locally with the authorized break-glass session:
   - set `rds_deletion_protection = false` and `alb_deletion_protection = false` in the prod tfvars (the guardrails refuse this, so the same change must comment out the matching preconditions in `environments/prod/guardrails.tf`);
   - delete the `terraform_data.destroy_guard` resource block.
5. **Destroy** with the break-glass session from a workstation: `terraform -chdir=environments/prod destroy`. RDS writes the final snapshot `metabase-prod-rds-final`. The KMS key and secrets enter their 30-day waiting periods, during which they can be restored.
6. **Clean up** after the waiting period: manual snapshots you no longer need, the log bucket (not force-deleted in prod; empty it first), the `metabase/prod/` state objects.

Keep the final snapshot and its KMS key for as long as the change ticket says. A snapshot encrypted with a deleted key cannot be restored.

## Cloudflare / external DNS

For automatic application DNS and ACM validation, set these inputs in `environments/dev/terraform.tfvars`
(also shown in the dev example):

```hcl
dns_provider         = "cloudflare"
cloudflare_zone_name = "finbert.ngo"
route53_zone_name    = null
metabase_hostname    = "metabase.finbert.ngo"
acm_certificate_arn  = null
```

Terraform looks up the existing Cloudflare zone by name and creates a DNS-only
CNAME from `metabase.finbert.ngo` to the ALB DNS name. When
`acm_certificate_arn = null`, it also requests the certificate, creates its
validation CNAME in Cloudflare, waits for ACM to issue the certificate, then
creates the HTTPS listener. A first deployment needs only one normal plan/apply;
no targeted certificate bootstrap or manual DNS step is needed in Cloudflare mode.

Create a [Cloudflare API token](https://developers.cloudflare.com/fundamentals/api/get-started/create-token/)
with `Zone:DNS:Edit` and `Zone:Zone:Read`, restricted to `finbert.ngo`. Export it as
`CLOUDFLARE_API_TOKEN` in your shell. The provider reads it directly from the
environment; do not put it in tfvars or commit it. Then run from `metabase/`:

```bash
make init ENV=dev
make plan ENV=dev
make apply ENV=dev
```

For a deployment created before DNS automation, import any existing application
or ACM validation record before applying so Terraform takes ownership of it.
Use each record's Zone ID and DNS Record ID from Cloudflare:

```bash
terraform -chdir=environments/dev import 'cloudflare_dns_record.metabase[0]' '<zone_id>/<application_record_id>'
terraform -chdir=environments/dev import 'cloudflare_dns_record.acm_validation[0]' '<zone_id>/<validation_record_id>'
```

Only import records that already exist. Keep the ACM validation CNAME for
automatic certificate renewal. After import, review a fresh plan before applying.
If `acm_certificate_arn` references an existing certificate, Terraform manages
only the application CNAME and leaves that certificate's validation DNS outside
this stack.

Use `dns_provider = "external"` and `cloudflare_zone_name = null` to manage the
application CNAME manually instead. This mode needs no Cloudflare token; use
`terraform -chdir=environments/dev output -json external_dns_record` to read the
name and target. With `dns_provider = "route53"`, the Route 53 zone is required
and Terraform does not call Cloudflare.

### Manual ACM certificate validation (external mode only)

This section is only for `dns_provider = "external"`. Cloudflare mode creates
validation DNS automatically. Both modes skip Route 53. If the certificate is
already validated, skip this section. For a new certificate with manually managed
DNS, create only the certificate and read its validation records before applying
the full stack:

```bash
terraform -chdir=environments/dev plan -target=module.stack.module.alb.aws_acm_certificate.this -out=tfplan-acm-dev
terraform -chdir=environments/dev apply tfplan-acm-dev
terraform -chdir=environments/dev output -json acm_dns_validation_records
```

Create every returned validation CNAME in the Cloudflare zone `finbert.ngo`, with
proxy status **DNS only**. Keep these records for ACM renewal. If a valid ACM
certificate covering the hostname already exists in `aws_region`, set its ARN in
`acm_certificate_arn` and skip the certificate bootstrap above. Then generate a
fresh full plan and deploy using the Makefile commands above.

### DNS proxy and ingress

The automatic application record uses **DNS only** with the current office/VPN
ALB ingress allowlist. With the Cloudflare proxy enabled, the ALB sees Cloudflare
source IPs instead; configure the allowed Cloudflare IP ranges and Cloudflare SSL
mode **Full (strict)** before enabling the proxy. The current Terraform resource
keeps proxying disabled.

CIDRs must use network addresses: `153.242.169.0/24` allows the specified /24;
`153.242.169.1/32` allows only that individual IP. `153.242.169.1/24` is invalid.

References: [ACM DNS validation](https://docs.aws.amazon.com/acm/latest/userguide/dns-validation.html),
[Cloudflare DNS record resource](https://registry.terraform.io/providers/cloudflare/cloudflare/latest/docs/resources/dns_record).
