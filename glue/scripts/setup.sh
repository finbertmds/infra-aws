#!/usr/bin/env bash
# Create the local Python environment (.venv) and check the toolchain.
# Usage: ./scripts/setup.sh            (PYTHON=python3.13 ./scripts/setup.sh to pick an interpreter)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ ! -d .venv ]]; then
  "${PYTHON:-python3}" -m venv .venv
fi
.venv/bin/python -m pip install --disable-pip-version-check -q -r requirements-dev.txt

echo "Python   : $(.venv/bin/python --version)"
for tool in terraform docker aws java; do
  if path="$(command -v "$tool")"; then
    printf '%-9s: %s\n' "$tool" "$path"
  else
    echo "WARNING: $tool not found (needed for: terraform=infra, docker=local TiDB/Glue, aws=deploy, java=local Spark)" >&2
  fi
done
echo "Setup done. Next: ./scripts/test.sh"
