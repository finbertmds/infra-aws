#!/usr/bin/env bash
# dremio-lab-services: start/stop/status/health of Dremio on the lab node.
#
# Installed to /usr/local/bin/dremio-lab-services by the bootstrap. Runs as root
# through SSM Run Command (scripts/lab.py and the SSM Automation stop document).
#
#   dremio-lab-services start  [--timeout N]  start dremio.service, wait for the Web UI
#   dremio-lab-services stop   [--timeout N]  graceful stop; docker kill after N seconds
#   dremio-lab-services status                unit, container, health, data volume usage
#   dremio-lab-services health                one HTTP check of the Web UI
#
# `start` also cancels the first-boot guard shutdown, because an AWS-side
# session schedule now owns the auto-stop.
#
# Exit codes: 0 ok, 2 usage, 3 Dremio not installed, 4 start timed out,
#             1 any other failure (unit failed, health check failed, kill failed).
#
# Environment overrides (tests): SYSTEMCTL_BIN, DOCKER_BIN, CURL_BIN,
# SHUTDOWN_BIN, JOURNALCTL_BIN, TIMEOUT_BIN, DF_BIN, DREMIO_LAB_HEALTH_URL,
# DREMIO_LAB_POLL_INTERVAL, DREMIO_LAB_DATA_MOUNT.
set -euo pipefail

SYSTEMCTL=${SYSTEMCTL_BIN:-systemctl}
DOCKER=${DOCKER_BIN:-docker}
CURL=${CURL_BIN:-curl}
SHUTDOWN=${SHUTDOWN_BIN:-shutdown}
JOURNALCTL=${JOURNALCTL_BIN:-journalctl}
TIMEOUT=${TIMEOUT_BIN:-timeout}
DF=${DF_BIN:-df}
HEALTH_URL=${DREMIO_LAB_HEALTH_URL:-http://127.0.0.1:9047/}
POLL=${DREMIO_LAB_POLL_INTERVAL:-5}
DATA_MOUNT=${DREMIO_LAB_DATA_MOUNT:-/dremio-data}
UNIT=dremio.service
CONTAINER=dremio

usage() {
  echo "usage: dremio-lab-services start|stop|status|health [--timeout SECONDS]" >&2
  exit 2
}

log() {
  printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

ACTION=${1:-}
[ -n "$ACTION" ] || usage
shift
WAIT=600
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout)
      [ $# -ge 2 ] || usage
      WAIT=$2
      shift 2
      ;;
    --timeout=*)
      WAIT=${1#*=}
      shift
      ;;
    *) usage ;;
  esac
done
case "$WAIT" in
  '' | *[!0-9]*) usage ;;
esac
[ "$WAIT" -ge 1 ] || usage
case "$ACTION" in
  start | stop | status | health) ;;
  *) usage ;;
esac

installed() {
  "$SYSTEMCTL" cat "$UNIT" >/dev/null 2>&1
}

healthy() {
  "$CURL" -fsS -o /dev/null --max-time 5 "$HEALTH_URL" >/dev/null 2>&1
}

container_running() {
  [ "$("$DOCKER" inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || true)" = "true" ]
}

do_start() {
  # Cancel the first-boot guard (no-op when none is pending).
  if "$SHUTDOWN" -c >/dev/null 2>&1; then
    log "cancelled pending OS shutdown (first-boot guard); the session schedule owns auto-stop"
  fi
  installed || {
    echo "dremio-lab-services: $UNIT is not installed; run the bootstrap (lab.py configure)" >&2
    exit 3
  }
  if ! "$SYSTEMCTL" is-active --quiet "$UNIT"; then
    log "starting $UNIT"
    "$SYSTEMCTL" reset-failed "$UNIT" >/dev/null 2>&1 || true
    "$SYSTEMCTL" start "$UNIT"
  else
    log "$UNIT already active"
  fi
  local waited=0
  while :; do
    if healthy; then
      log "Dremio Web UI is up ($HEALTH_URL) after ${waited}s"
      return 0
    fi
    if "$SYSTEMCTL" is-failed --quiet "$UNIT"; then
      log "ERROR: $UNIT failed; last log lines:"
      "$JOURNALCTL" -u "$UNIT" -n 50 --no-pager 2>/dev/null || true
      exit 1
    fi
    if [ "$waited" -ge "$WAIT" ]; then
      log "ERROR: Dremio did not answer on $HEALTH_URL within ${WAIT}s"
      "$JOURNALCTL" -u "$UNIT" -n 50 --no-pager 2>/dev/null || true
      exit 4
    fi
    sleep "$POLL"
    waited=$((waited + POLL))
  done
}

do_stop() {
  if ! "$SYSTEMCTL" is-active --quiet "$UNIT" && ! container_running; then
    log "Dremio is already stopped"
    return 0
  fi
  log "stopping $UNIT (graceful, up to ${WAIT}s)"
  if "$TIMEOUT" "$WAIT" "$SYSTEMCTL" stop "$UNIT"; then
    log "$UNIT stopped"
  else
    log "WARNING: $UNIT did not stop within ${WAIT}s"
  fi
  if container_running; then
    log "WARNING: container still running; docker kill $CONTAINER"
    if ! "$DOCKER" kill "$CONTAINER" >/dev/null 2>&1; then
      log "ERROR: docker kill failed"
      exit 1
    fi
  fi
  return 0
}

do_status() {
  local unit_state
  unit_state=$("$SYSTEMCTL" is-active "$UNIT" 2>/dev/null || true)
  echo "unit: $UNIT ${unit_state:-unknown}"
  if container_running; then
    echo "container: $CONTAINER running"
  else
    echo "container: $CONTAINER not running"
  fi
  if healthy; then
    echo "health: OK ($HEALTH_URL)"
  else
    echo "health: not responding ($HEALTH_URL)"
  fi
  # Bounded: df can block on an unhealthy mount.
  "$TIMEOUT" 10 "$DF" -hP "$DATA_MOUNT" 2>/dev/null | tail -n 1 | awk '{print "data volume: " $6 " used " $3 " of " $2 " (" $5 ")"}' || true
}

case "$ACTION" in
  start) do_start ;;
  stop) do_stop ;;
  status) do_status ;;
  health)
    if healthy; then
      echo "OK"
    else
      echo "Dremio is not responding on $HEALTH_URL" >&2
      exit 1
    fi
    ;;
esac
