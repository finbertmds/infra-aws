#!/usr/bin/env bash
# Install or update TiUP and its cluster component for the invoking user.
# Run as the TiUP owner (ubuntu) on the control node by `python3 scripts/lab.py deploy`:
#   tiup-setup.sh [TIDB_VERSION]
# With TIDB_VERSION (for example v8.5.0) it also installs ctl:TIDB_VERSION, so
# pd-ctl matches the cluster. Safe to run again.
set -euo pipefail

TIDB_VERSION=${1:-}
TIUP_HOME_DIR=${TIUP_HOME:-$HOME/.tiup}
TIUP="$TIUP_HOME_DIR/bin/tiup"
INSTALL_URL=https://tiup-mirrors.pingcap.com/install.sh

if [ "$(id -u)" -eq 0 ]; then
  echo "tiup-setup: run as the TiUP owner, not root" >&2
  exit 2
fi
if [ -n "$TIDB_VERSION" ] && ! [[ "$TIDB_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "tiup-setup: invalid TiDB version '$TIDB_VERSION'" >&2
  exit 2
fi

if [ -x "$TIUP" ]; then
  echo "tiup-setup: TiUP already installed at $TIUP"
else
  echo "tiup-setup: installing TiUP from $INSTALL_URL"
  installer=$(mktemp)
  trap 'rm -f "$installer"' EXIT
  curl --proto '=https' --tlsv1.2 -sSf --retry 3 --max-time 300 -o "$installer" "$INSTALL_URL"
  sh "$installer"
fi

"$TIUP" --version
# install is a no-op when present; update moves cluster to the latest release.
"$TIUP" install cluster
"$TIUP" update cluster
if [ -n "$TIDB_VERSION" ]; then
  "$TIUP" install "ctl:$TIDB_VERSION"
fi
"$TIUP" cluster --version
echo "tiup-setup: done"
