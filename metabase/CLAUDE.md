# CLAUDE.md – metabase/

Guidance for working in this directory.

## What this is

Terraform for Metabase OSS on ECS Fargate + RDS PostgreSQL in `ap-northeast-1`, with two environments (`dev`, `prod`) as separate root modules that both call `modules/stack`. Docs in `docs/` are the design record; keep them in step with code.

## Rules

- Never run `terraform apply`, `destroy`, or any AWS-mutating command without the user's explicit go-ahead for that environment. `plan` needs credentials and also requires asking first.
- Offline checks are always safe: `make validate ENV=dev`, `make validate ENV=prod`, `scripts/check-env-config.sh`.
- Do not use Terraform workspaces. Environments are `environments/dev` and `environments/prod`.
- `environments/dev/variables.tf` and `environments/prod/variables.tf` must stay byte-identical. Edit dev, copy to prod. `modules/stack/variables.tf` mirrors them minus provider-level and pipeline-only variables (`aws_region`, `allowed_account_ids`, `owner`, `cost_center`, `additional_tags`, `metabase_version`, `pre_deploy_snapshot`, `manual_snapshot_retention_count`).
- Every new variable goes into both `terraform.tfvars.example` files under the right category, with a comment if the user must replace it. `check-env-config.sh` enforces this.
- Production-only rules belong in `environments/prod/guardrails.tf` with a matching test in `environments/prod/tests/guardrails.tftest.hcl`. Cross-variable rules for both environments belong in variable `validation` blocks.
- No secrets in variables, tfvars, outputs or state. Generate with `ephemeral` resources and write with write-only arguments (`*_wo`, `*_wo_version`).
- Names follow `{project_name}-{environment}-{resource_type}`; ALB and target group names must stay ≤ 32 characters.
- Do not rotate `/metabase/{env}/encryption-key` by regenerating it; see docs/security.md.
- PROD images must be ECR digests in `metabase-prod`, promoted from `metabase-dev` by digest. Never rebuild for PROD.
- Pin GitHub Actions by commit SHA with the version in a comment.
- Commit `.terraform.lock.hcl` for `bootstrap/`, `environments/dev/`, `environments/prod/`. After changing providers run `terraform providers lock -platform=linux_amd64 -platform=darwin_arm64 -platform=darwin_amd64`.

## Commands

```bash
make validate ENV=dev      # fmt check, validate, terraform test, config check, tflint if installed
make validate ENV=prod
make scan ENV=dev          # trivy + checkov if installed
terraform -chdir=environments/prod test
```

`make init` uses a local backend; existing S3 directories migrate with `make init-migrate ENV=<env>`. State lives in `environments/<env>/terraform.tfstate` and must stay out of Git. `make plan/apply/status` need `terraform.tfvars` and AWS credentials (`environments/<env>/.env` → `AWS_PROFILE`).
