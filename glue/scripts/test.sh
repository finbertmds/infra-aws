#!/usr/bin/env bash
# Run the tests that work without AWS.
# Usage: ./scripts/test.sh [--integration] [--terraform]
#   --integration  also run tests/integration against a LOCAL TiDB (docker compose ... up -d tidb).
#                  Requires TIDB_HOST; the test database name must start with etl_it / etl_local.
#   --terraform    also run the offline Terraform tests (mocked AWS provider).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

integration=false
terraform=false
for arg in "$@"; do
  case "$arg" in
    --integration) integration=true ;;
    --terraform) terraform=true ;;
    *) echo "Usage: $0 [--integration] [--terraform]" >&2; exit 2 ;;
  esac
done
[[ -x .venv/bin/python ]] || { echo "Run ./scripts/setup.sh first" >&2; exit 1; }

targets=(tests/unit)
if [[ "$integration" == true ]]; then
  [[ -n "${TIDB_HOST:-}" ]] || { echo "Set TIDB_HOST (local TiDB only)" >&2; exit 1; }
  targets+=(tests/integration)
fi
.venv/bin/python -B -m pytest -p no:cacheprovider -q "${targets[@]}"

if [[ "$terraform" == true ]]; then
  terraform -chdir=infra/modules/platform init -input=false >/dev/null
  terraform -chdir=infra/modules/platform test
fi
