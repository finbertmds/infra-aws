#!/usr/bin/env bash
# Post-deploy smoke test. Usage: scripts/smoke-test.sh https://metabase-dev.example.com [expected_version]
set -euo pipefail

URL="${1:?usage: smoke-test.sh <url> [expected_version]}"
EXPECTED_VERSION="${2:-}"
DEADLINE=$((SECONDS + ${SMOKE_TIMEOUT_SECONDS:-600}))

echo "Waiting for $URL/api/health"
until body=$(curl -fsS --max-time 10 "$URL/api/health" 2>/dev/null) && [[ "$body" == *'"ok"'* ]]; do
  if ((SECONDS > DEADLINE)); then
    echo "FAIL: /api/health not ok before timeout (last body: ${body:-none})" >&2
    exit 1
  fi
  sleep 10
done
echo "ok:   /api/health = $body"

code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${URL/https:/http:}/")
if [[ "$code" != "301" ]]; then
  echo "FAIL: HTTP did not redirect to HTTPS (status $code)" >&2
  exit 1
fi
echo "ok:   HTTP redirects to HTTPS"

props=$(curl -fsS --max-time 15 "$URL/api/session/properties")
version=$(printf '%s' "$props" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("version",{}).get("tag",""))')
echo "ok:   Metabase reports version ${version:-unknown}"
if [[ -n "$EXPECTED_VERSION" && "$version" != "$EXPECTED_VERSION" ]]; then
  echo "FAIL: expected $EXPECTED_VERSION, got $version" >&2
  exit 1
fi

page=$(curl -fsS --max-time 10 "$URL/")
if ! grep -qi '<title>Metabase' <<<"$page"; then
  echo "FAIL: login page did not render" >&2
  exit 1
fi
echo "ok:   login page renders"
