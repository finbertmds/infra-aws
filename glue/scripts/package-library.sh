#!/usr/bin/env bash
# Build the wheels uploaded to s3://<etl-bucket>/libraries/ by Terraform:
#   dist/etl_framework-<ver>-py3-none-any.whl   (this repository, pure Python)
#   dist/PyMySQL-1.1.1-py3-none-any.whl         (pure Python, works on Python 3.9 - 3.13)
# Glue jobs run without internet access, so every dependency is shipped as a wheel.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

py=.venv/bin/python
[[ -x "$py" ]] || { echo "Run ./scripts/setup.sh first" >&2; exit 1; }

rm -rf dist
mkdir dist
"$py" -m pip wheel . --disable-pip-version-check --no-deps -q -w dist
"$py" -m pip download "PyMySQL==1.1.1" --disable-pip-version-check --no-deps --only-binary=:all: -q -d dist
rm -rf build src/etl_framework.egg-info
wc -c dist/*
