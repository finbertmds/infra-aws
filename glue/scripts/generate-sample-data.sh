#!/usr/bin/env bash
# Regenerate the synthetic sample data (sample_data/) and the config-derived SQL.
# Usage: ./scripts/generate-sample-data.sh [--large N]
#   --large N  also write N extra POS lines to sample_data/pos_transaction/generated/ (not committed).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

py=.venv/bin/python
[[ -x "$py" ]] || py=python3
"$py" -B scripts/generate_sample_data.py "$@"
"$py" -B scripts/render_sql.py
