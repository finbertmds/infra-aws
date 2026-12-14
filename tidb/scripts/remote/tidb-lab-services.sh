#!/usr/bin/env bash
# tidb-lab-services: start/stop/status of the TiDB lab cluster through TiUP.
#
# Installed by `python3 scripts/lab.py deploy` to /usr/local/bin/tidb-lab-services
# on the control node. Runs as root (SSM Run Command) and calls TiUP as TIUP_USER.
# Contract: docs/contract.md ("Script dịch vụ trên node điều khiển").
#
#   tidb-lab-services start  [--step-timeout N]   pd -> tikv -> tiflash -> tidb -> tiproxy -> prometheus -> grafana
#   tidb-lab-services stop   [--step-timeout N]   grafana -> prometheus -> tiproxy -> tidb -> tiflash -> tikv -> pd
#   tidb-lab-services status [--step-timeout N]   tiup cluster display
#
# Exit codes: 0 ok, 2 usage, 3 TiUP missing or cluster not deployed,
#             4 a start step timed out, 1 any other failure.
#
# Environment overrides (tests): TIDB_LAB_SERVICES_ENV (config file),
# TIUP_BIN (tiup binary), TIDB_LAB_NO_SUDO=1 (call tiup directly).
set -euo pipefail

ENV_FILE=${TIDB_LAB_SERVICES_ENV:-/etc/tidb-lab/services.env}
START_ORDER=(pd tikv tiflash tidb tiproxy prometheus grafana)
STOP_ORDER=(grafana prometheus tiproxy tidb tiflash tikv pd)

usage() {
  echo "usage: tidb-lab-services start|stop|status [--step-timeout SECONDS]" >&2
  exit 2
}

log() {
  printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

ACTION=${1:-}
[ -n "$ACTION" ] || usage
shift
STEP=300
while [ $# -gt 0 ]; do
  case "$1" in
    --step-timeout)
      [ $# -ge 2 ] || usage
      STEP=$2
      shift 2
      ;;
    --step-timeout=*)
      STEP=${1#*=}
      shift
      ;;
    *) usage ;;
  esac
done
case "$STEP" in
  '' | *[!0-9]*) usage ;;
esac
[ "$STEP" -ge 1 ] || usage
case "$ACTION" in
  start | stop | status) ;;
  *) usage ;;
esac

# Read KEY=VALUE lines without executing the file.
CLUSTER_NAME=""
TIUP_USER=""
if [ -r "$ENV_FILE" ]; then
  while IFS='=' read -r key value; do
    case "$key" in
      CLUSTER_NAME) CLUSTER_NAME=$value ;;
      TIUP_USER) TIUP_USER=$value ;;
    esac
  done <"$ENV_FILE"
fi
if [ -z "$CLUSTER_NAME" ] || [ -z "$TIUP_USER" ]; then
  echo "tidb-lab-services: CLUSTER_NAME and TIUP_USER must be set in $ENV_FILE" >&2
  exit 3
fi

TIUP_BIN=${TIUP_BIN:-/home/$TIUP_USER/.tiup/bin/tiup}
if [ ! -x "$TIUP_BIN" ]; then
  echo "tidb-lab-services: TiUP not found at $TIUP_BIN; cluster not deployed" >&2
  exit 3
fi

if [ "${TIDB_LAB_NO_SUDO:-0}" = "1" ] || [ "$(id -un)" = "$TIUP_USER" ]; then
  TIUP=("$TIUP_BIN")
else
  TIUP=(sudo -u "$TIUP_USER" -H "$TIUP_BIN")
fi

# TiUP waits this long for each instance; keep it below the step timeout.
WAIT=$((STEP > 60 ? STEP - 30 : STEP))

# Cluster must be listed by TiUP; then read which roles it has.
if ! LIST=$(timeout "$STEP" "${TIUP[@]}" cluster list 2>&1); then
  echo "tidb-lab-services: tiup cluster list failed; cluster not deployed" >&2
  printf '%s\n' "$LIST" >&2
  exit 3
fi
if ! printf '%s\n' "$LIST" | awk -v n="$CLUSTER_NAME" '$1 == n { found = 1 } END { exit !found }'; then
  echo "tidb-lab-services: cluster $CLUSTER_NAME is not deployed" >&2
  exit 3
fi

display_rc=0
DISPLAY=$(timeout "$STEP" "${TIUP[@]}" cluster display "$CLUSTER_NAME" 2>&1) || display_rc=$?
if [ "$display_rc" -ne 0 ] && [ "$display_rc" -ne 124 ]; then
  printf '%s\n' "$DISPLAY" >&2
  echo "tidb-lab-services: tiup cluster display $CLUSTER_NAME failed (exit $display_rc)" >&2
  exit 3
fi

if [ "$ACTION" = "status" ]; then
  printf '%s\n' "$DISPLAY"
  if [ "$display_rc" -eq 124 ]; then
    echo "tidb-lab-services: tiup cluster display timed out after ${STEP}s" >&2
    exit 1
  fi
  exit 0
fi

# Roles present in the topology (Role column of the display table). If display
# timed out, attempt every role rather than skip a role that may be running.
has_role() {
  if [ "$display_rc" -eq 124 ]; then
    return 0
  fi
  printf '%s\n' "$DISPLAY" | awk -v r="$1" '$1 ~ /:[0-9]+$/ && $2 == r { found = 1 } END { exit !found }'
}

run_step() {
  local verb=$1 role=$2 rc=0
  log "$verb $role (timeout ${STEP}s)"
  timeout "$STEP" "${TIUP[@]}" cluster "$verb" "$CLUSTER_NAME" -R "$role" --wait-timeout "$WAIT" || rc=$?
  if [ "$rc" -eq 124 ]; then
    log "$verb $role timed out after ${STEP}s"
  elif [ "$rc" -ne 0 ]; then
    log "$verb $role failed (exit $rc)"
  else
    log "$verb $role done"
  fi
  return "$rc"
}

if [ "$ACTION" = "start" ]; then
  for role in "${START_ORDER[@]}"; do
    if ! has_role "$role"; then
      log "skip $role (not in topology)"
      continue
    fi
    rc=0
    run_step start "$role" || rc=$?
    if [ "$rc" -ne 0 ]; then
      log "start aborted at $role; later roles were not started"
      [ "$rc" -eq 124 ] && exit 4
      exit 1
    fi
  done
  log "start complete"
  exit 0
fi

# stop: keep going so every role gets a chance; the caller still stops EC2.
failed=()
for role in "${STOP_ORDER[@]}"; do
  if ! has_role "$role"; then
    log "skip $role (not in topology)"
    continue
  fi
  run_step stop "$role" || failed+=("$role")
done
if [ "${#failed[@]}" -gt 0 ]; then
  log "stop finished with failures: ${failed[*]}"
  exit 1
fi
log "stop complete"
exit 0
