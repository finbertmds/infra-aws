#!/usr/bin/env bash
# Static checks + packaging. Does not touch AWS.
#   1. Python syntax for Python 3.9 (Glue Python Shell) and 3.13 (Glue 6.0)
#   2. config-derived SQL is up to date
#   3. wheels (dist/)
#   4. terraform fmt -check, init -backend=false, validate (all environments + bootstrap)
# Usage: ./scripts/build.sh [--skip-terraform]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

skip_terraform=false
for arg in "$@"; do
  case "$arg" in
    --skip-terraform) skip_terraform=true ;;
    *) echo "Usage: $0 [--skip-terraform]" >&2; exit 2 ;;
  esac
done
py=.venv/bin/python
[[ -x "$py" ]] || { echo "Run ./scripts/setup.sh first" >&2; exit 1; }

echo "== Python syntax (3.9 / 3.13 grammar)"
"$py" -B scripts/check_syntax.py

echo "== Generated SQL up to date"
"$py" -B scripts/render_sql.py --check || {
  echo "Run ./scripts/generate-sample-data.sh (render_sql) and commit" >&2
  exit 1
}

echo "== Package"
./scripts/package-library.sh

if [[ "$skip_terraform" == false ]]; then
  echo "== Terraform"
  terraform -chdir=infra fmt -check -recursive || {
    echo "terraform fmt -check failed (run terraform fmt -recursive infra)" >&2
    exit 1
  }
  for dir in environments/dev environments/stg environments/prd bootstrap; do
    terraform -chdir="infra/$dir" init -backend=false -input=false >/dev/null
    terraform -chdir="infra/$dir" validate
  done
fi
echo "Build OK"
