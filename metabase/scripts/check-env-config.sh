#!/usr/bin/env bash
# Environment configuration checks (no AWS calls):
#  1. environments/dev/variables.tf and environments/prod/variables.tf are identical.
#  2. Every key in terraform.tfvars.example is a declared variable, and every
#     variable without a default appears in the example.
#  3. The example plans offline (mocked providers) and passes all validations.
# Usage: scripts/check-env-config.sh [dev|prod]   (default: both)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ $# -eq 0 ]]; then set -- dev prod; fi
status=0

if ! diff -q "$ROOT/environments/dev/variables.tf" "$ROOT/environments/prod/variables.tf" >/dev/null; then
  echo "FAIL: environments/dev/variables.tf and environments/prod/variables.tf differ" >&2
  status=1
else
  echo "ok:   dev and prod variables.tf are identical"
fi

for env in "$@"; do
  case "$env" in dev | prod) ;; *) echo "unknown environment: $env" >&2; exit 2 ;; esac
  dir="$ROOT/environments/$env"
  example="$dir/terraform.tfvars.example"

  declared=$(grep -E '^variable "' "$dir/variables.tf" | sed -E 's/^variable "([^"]+)".*/\1/' | sort)
  required=$(awk '
    /^variable "/ { name=$2; gsub(/"/, "", name); has_default=0 }
    /^variable "/,/^}/ {
      if ($0 ~ /^  default[[:space:]]*=/) has_default=1
      if ($0 ~ /^}/) { if (!has_default) print name }
    }' "$dir/variables.tf" | sort)
  used=$(grep -E '^[a-z0-9_]+[[:space:]]*=' "$example" | sed -E 's/^([a-z0-9_]+).*/\1/' | sort -u)

  undeclared=$(comm -13 <(echo "$declared") <(echo "$used"))
  missing_required=$(comm -23 <(echo "$required") <(echo "$used"))
  not_in_example=$(comm -23 <(echo "$declared") <(echo "$used"))

  if [[ -n "$undeclared" ]]; then
    echo "FAIL [$env]: keys in terraform.tfvars.example with no variable: $undeclared" >&2
    status=1
  fi
  if [[ -n "$missing_required" ]]; then
    echo "FAIL [$env]: required variables missing from terraform.tfvars.example: $missing_required" >&2
    status=1
  fi
  if [[ -n "$not_in_example" ]]; then
    echo "FAIL [$env]: declared variables not documented in terraform.tfvars.example: $not_in_example" >&2
    status=1
  fi
  if grep -nEi '(password|secret|token|api_key|private_key)[[:space:]]*=' "$example" | grep -v '^\s*#' >/dev/null; then
    echo "FAIL [$env]: terraform.tfvars.example appears to contain a credential" >&2
    status=1
  fi
  [[ $status -eq 0 ]] && echo "ok:   [$env] tfvars example keys match variables.tf ($(echo "$used" | wc -l | tr -d ' ') keys)"

  if [[ ! -d "$dir/.terraform" ]]; then
    terraform -chdir="$dir" init -backend=false -input=false >/dev/null
  fi
  if terraform -chdir="$dir" test -no-color -test-directory=tests/examples -var-file=terraform.tfvars.example >/dev/null; then
    echo "ok:   [$env] terraform.tfvars.example plans offline"
  else
    echo "FAIL [$env]: terraform.tfvars.example does not plan; run:" >&2
    echo "      terraform -chdir=$dir test -test-directory=tests/examples -var-file=terraform.tfvars.example" >&2
    status=1
  fi
done

exit $status
