#!/usr/bin/env bash
# Plan (and optionally apply) one environment. NEVER runs apply unless --apply is given,
# and asks for an explicit confirmation of the environment name before applying.
# Usage:
#   ./scripts/deploy.sh --environment dev            # build + terraform plan only
#   ./scripts/deploy.sh --environment dev --apply    # plan, confirm, apply the saved plan
# Prerequisites: AWS credentials (profile/SSO) for the target account, infra/environments/<env>/
# backend.hcl and terraform.tfvars created from the *.example files.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

usage() { echo "Usage: $0 --environment dev|stg|prd [--apply]" >&2; exit 2; }

environment=""
apply=false
while (($#)); do
  case "$1" in
    --environment) (($# >= 2)) || usage; environment="$2"; shift 2 ;;
    --apply) apply=true; shift ;;
    *) usage ;;
  esac
done
case "$environment" in dev | stg | prd) ;; *) usage ;; esac

env_dir="infra/environments/$environment"
for f in backend.hcl terraform.tfvars; do
  [[ -f "$env_dir/$f" ]] || { echo "Missing $env_dir/$f (copy from $f.example)" >&2; exit 1; }
done

./scripts/build.sh --skip-terraform

terraform -chdir="$env_dir" init -input=false -backend-config=backend.hcl
terraform -chdir="$env_dir" plan -input=false -out=tfplan

if [[ "$apply" == false ]]; then
  echo "Plan saved to $env_dir/tfplan. Re-run with --apply to apply it."
  exit 0
fi
read -r -p "Type the environment name ($environment) to apply this plan: " answer
[[ "$answer" == "$environment" ]] || { echo "Aborted." >&2; exit 1; }
terraform -chdir="$env_dir" apply -input=false tfplan
echo "Applied. Next: put the TiDB secret value, run sql/ migrations, upload the CA (docs/08_deployment_guide.md)."
