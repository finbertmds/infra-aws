#!/usr/bin/env bash
# airbyte-lab-services: install/start/stop/status of Airbyte (abctl + kind) on the lab node.
#
# Installed to /usr/local/bin/airbyte-lab-services by the bootstrap
# (terraform/templates/bootstrap.sh.tftpl). Runs as root.
#
#   airbyte-lab-services up                    systemd ExecStart of airbyte-lab.service: install
#                                              Airbyte if needed (or if version/values changed),
#                                              otherwise start the existing kind node; wait for
#                                              the API; complete the first-run setup with
#                                              ADMIN_EMAIL; store credentials in SSM
#   airbyte-lab-services down                  systemd ExecStop: drain running syncs, stop kind node
#   airbyte-lab-services start [--timeout N]   used by lab.py: cancel first-boot guard, start the
#                                              unit, wait until the API answers
#   airbyte-lab-services stop  [--timeout N]   used by the stop automation: bounded graceful stop,
#                                              docker kill as a last resort
#   airbyte-lab-services install               force `abctl local install` (configure mode)
#   airbyte-lab-services setup-admin           complete the Airbyte first-run setup / set the admin
#                                              email to ADMIN_EMAIL, then credentials-sync
#   airbyte-lab-services credentials-sync      copy `abctl local credentials` into SSM SecureString
#   airbyte-lab-services status | health
#
# Exit codes: 0 ok, 2 usage, 3 not installed / precondition, 4 timeout, 1 other failure.
# Secrets are never printed: credentials go from abctl to SSM through a 0600 file in /run.
#
# Environment overrides (tests): AIRBYTE_LAB_ENV, SYSTEMCTL_BIN, DOCKER_BIN, CURL_BIN,
# SHUTDOWN_BIN, JOURNALCTL_BIN, TIMEOUT_BIN, ABCTL_BIN, AWS_BIN, MOUNTPOINT_BIN,
# AIRBYTE_LAB_POLL_INTERVAL, AIRBYTE_LAB_RUN_DIR, AIRBYTE_LAB_UP_HEALTH_WAIT,
# AIRBYTE_LAB_START_HEALTH_WAIT.
set -euo pipefail

ENV_FILE=${AIRBYTE_LAB_ENV:-/etc/airbyte-lab/airbyte.env}
SYSTEMCTL=${SYSTEMCTL_BIN:-systemctl}
DOCKER=${DOCKER_BIN:-docker}
CURL=${CURL_BIN:-curl}
SHUTDOWN=${SHUTDOWN_BIN:-shutdown}
JOURNALCTL=${JOURNALCTL_BIN:-journalctl}
TIMEOUT=${TIMEOUT_BIN:-timeout}
ABCTL=${ABCTL_BIN:-/usr/local/bin/abctl}
AWS=${AWS_BIN:-aws}
MOUNTPOINT=${MOUNTPOINT_BIN:-mountpoint}
POLL=${AIRBYTE_LAB_POLL_INTERVAL:-10}
RUN_DIR=${AIRBYTE_LAB_RUN_DIR:-/run/airbyte-lab}
UP_HEALTH_WAIT=${AIRBYTE_LAB_UP_HEALTH_WAIT:-900}
START_HEALTH_WAIT=${AIRBYTE_LAB_START_HEALTH_WAIT:-120}
UNIT=airbyte-lab.service
KIND_NODE=airbyte-abctl-control-plane
NAMESPACE=airbyte-abctl

usage() {
  echo "usage: airbyte-lab-services up|down|start|stop|install|setup-admin|credentials-sync|status|health [--timeout SECONDS]" >&2
  exit 2
}

log() {
  printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

ACTION=${1:-}
[ -n "$ACTION" ] || usage
shift
WAIT=1800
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
  up | down | start | stop | install | setup-admin | credentials-sync | status | health) ;;
  *) usage ;;
esac

# --- configuration (KEY=VALUE, never executed) -------------------------------------
DATA_MOUNT=""
ABCTL_HOME=""
CHART_VERSION=""
PORT="8000"
INGRESS_HOST=""
LOW_RESOURCE_MODE="false"
VALUES_FILE=""
SYNC_DRAIN_SECONDS="120"
STOP_TIMEOUT="180"
CREDENTIALS_PREFIX=""
ADMIN_EMAIL=""
REGION=""
if [ -r "$ENV_FILE" ]; then
  while IFS='=' read -r key value; do
    case "$key" in
      DATA_MOUNT) DATA_MOUNT=$value ;;
      ABCTL_HOME) ABCTL_HOME=$value ;;
      CHART_VERSION) CHART_VERSION=$value ;;
      PORT) PORT=$value ;;
      INGRESS_HOST) INGRESS_HOST=$value ;;
      LOW_RESOURCE_MODE) LOW_RESOURCE_MODE=$value ;;
      VALUES_FILE) VALUES_FILE=$value ;;
      SYNC_DRAIN_SECONDS) SYNC_DRAIN_SECONDS=$value ;;
      STOP_TIMEOUT) STOP_TIMEOUT=$value ;;
      CREDENTIALS_PREFIX) CREDENTIALS_PREFIX=$value ;;
      ADMIN_EMAIL) ADMIN_EMAIL=$value ;;
      REGION) REGION=$value ;;
    esac
  done <"$ENV_FILE"
fi
for n in "$PORT" "$SYNC_DRAIN_SECONDS" "$STOP_TIMEOUT"; do
  case "$n" in
    '' | *[!0-9]*)
      echo "airbyte-lab-services: invalid numeric value '$n' in $ENV_FILE" >&2
      exit 3
      ;;
  esac
done

require_config() {
  if [ -z "$DATA_MOUNT" ] || [ -z "$ABCTL_HOME" ] || [ -z "$CHART_VERSION" ] || [ -z "$VALUES_FILE" ]; then
    echo "airbyte-lab-services: $ENV_FILE is missing or incomplete; run the bootstrap (lab.py configure)" >&2
    exit 3
  fi
  if ! "$MOUNTPOINT" -q "$DATA_MOUNT"; then
    echo "airbyte-lab-services: $DATA_MOUNT is not mounted; refusing to run Airbyte on the root disk" >&2
    exit 3
  fi
}

# --- helpers ---------------------------------------------------------------------------
healthy() {
  local path
  for path in /api/v1/health /api/public/v1/health; do
    if "$CURL" -fsS -o /dev/null --max-time 5 "http://127.0.0.1:$PORT$path" >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

wait_healthy() {
  local limit=$1 waited=0
  while :; do
    if healthy; then
      log "Airbyte API answers on port $PORT after ${waited}s"
      return 0
    fi
    if [ "$waited" -ge "$limit" ]; then
      return 1
    fi
    sleep "$POLL"
    waited=$((waited + POLL))
  done
}

node_state() {
  "$DOCKER" inspect -f '{{.State.Running}}' "$KIND_NODE" 2>/dev/null || echo missing
}

desired_marker() {
  local values_sum
  values_sum=$(sha256sum "$VALUES_FILE" | awk '{print $1}')
  echo "chart=$CHART_VERSION values=$values_sum low_resource=$LOW_RESOURCE_MODE port=$PORT host=$INGRESS_HOST abctl=$("$ABCTL" version 2>/dev/null | head -n1 | tr -d '[:space:]')"
}

marker_file() {
  echo "$DATA_MOUNT/state/installed"
}

running_syncs() {
  # Replication (sync) job pods of the abctl namespace. Best effort: an empty
  # answer also means "cannot tell", the caller still applies its timeout.
  "$DOCKER" exec "$KIND_NODE" kubectl --kubeconfig /etc/kubernetes/admin.conf \
    get pods -n "$NAMESPACE" --field-selector=status.phase=Running -o name 2>/dev/null |
    grep -c -E 'replication-job|orchestrator-repl' || true
}

do_install() {
  require_config
  local args=(local install --chart-version "$CHART_VERSION" --port "$PORT" --values "$VALUES_FILE" --insecure-cookies --no-browser)
  if [ "$LOW_RESOURCE_MODE" = "true" ]; then
    args+=(--low-resource-mode)
  fi
  if [ -n "$INGRESS_HOST" ]; then
    args+=(--host "$INGRESS_HOST")
  fi
  # AL2023 mounts /tmp as tmpfs (half of RAM). kind stages multi-GB image
  # archives there via abctl; use the data EBS volume even in low-resource mode.
  local install_tmp="$DATA_MOUNT/tmp"
  mkdir -p "$DATA_MOUNT/state" "$DATA_MOUNT/logs" "$install_tmp"
  chmod 0700 "$install_tmp"
  log "running abctl ${args[*]} (can take up to 30 minutes; log: $DATA_MOUNT/logs/abctl-install.log)"
  if ! TMPDIR="$install_tmp" HOME="$ABCTL_HOME" "$TIMEOUT" 2700 "$ABCTL" "${args[@]}" >>"$DATA_MOUNT/logs/abctl-install.log" 2>&1; then
    log "ERROR: abctl local install failed; see $DATA_MOUNT/logs/abctl-install.log"
    return 1
  fi
  desired_marker >"$(marker_file)"
  log "abctl local install finished"
}

instance_configured() {
  # True when the first-run setup is done and the login email is ADMIN_EMAIL.
  local config
  config=$("$CURL" -fsS --max-time 10 "http://localhost:$PORT/api/v1/instance_configuration" 2>/dev/null | tr -d '[:space:]') || return 1
  case "$config" in *'"initialSetupComplete":true'*) ;; *) return 1 ;; esac
  case "$config" in *"\"defaultOrganizationEmail\":\"$ADMIN_EMAIL\""*) ;; *) return 1 ;; esac
}

admin_setup() {
  # Same call as the /setup page of the UI. Login needs the email saved here plus
  # the password generated by Airbyte. The endpoint takes no token.
  [ -n "$ADMIN_EMAIL" ] || return 0
  case "$ADMIN_EMAIL" in
    *[!A-Za-z0-9._%+@-]*)
      log "WARNING: ADMIN_EMAIL has unsupported characters; admin email not set"
      return 1
      ;;
  esac
  if instance_configured; then
    log "Airbyte setup already complete for the configured admin email"
    return 0
  fi
  local attempt
  for attempt in 1 2 3 4 5; do
    if "$CURL" -fsS -o /dev/null --max-time 30 -H 'Content-Type: application/json' \
      --data "{\"email\":\"$ADMIN_EMAIL\",\"anonymousDataCollection\":true,\"initialSetupComplete\":true,\"displaySetupWizard\":false}" \
      "http://localhost:$PORT/api/v1/instance_configuration/setup" >/dev/null 2>&1 && instance_configured; then
      log "Airbyte setup completed; admin email set"
      return 0
    fi
    log "Airbyte setup attempt $attempt failed"
    sleep "$POLL"
  done
  log "WARNING: could not set the admin email; retry with: airbyte-lab-services setup-admin"
  return 1
}

credentials_sync() {
  require_config
  if [ -z "$CREDENTIALS_PREFIX" ] || [ -z "$REGION" ]; then
    log "credentials-sync: CREDENTIALS_PREFIX/REGION not configured; skipping"
    return 0
  fi
  mkdir -p "$RUN_DIR"
  chmod 0700 "$RUN_DIR" 2>/dev/null || true
  local raw="$RUN_DIR/credentials.txt"
  (
    umask 077
    HOME="$ABCTL_HOME" "$ABCTL" local credentials 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' >"$raw"
  ) || {
    rm -f "$raw"
    log "WARNING: abctl local credentials failed; credentials not stored in SSM"
    return 0
  }
  local sum_file="$DATA_MOUNT/state/credentials.sha256" new_sum
  new_sum=$(sha256sum "$raw" | awk '{print $1}')
  if [ -f "$sum_file" ] && [ "$(cat "$sum_file")" = "$new_sum" ]; then
    rm -f "$raw"
    log "credentials unchanged; SSM parameters left as they are"
    return 0
  fi
  local field name value tmp stored=0
  for field in Email Password Client-Id Client-Secret; do
    value=$(sed -n "s/^[[:space:]]*$field:[[:space:]]*//p" "$raw" | head -n1 | tr -d '\r')
    [ -n "$value" ] || continue
    case "$value" in '[not set]' | '<not set>') continue ;; esac
    name="$CREDENTIALS_PREFIX/$(echo "$field" | tr '[:upper:]' '[:lower:]')"
    tmp="$RUN_DIR/value"
    (
      umask 077
      printf '%s' "$value" >"$tmp"
    )
    if "$AWS" ssm put-parameter --region "$REGION" --name "$name" --type SecureString \
      --overwrite --value "file://$tmp" >/dev/null 2>&1; then
      stored=$((stored + 1))
    else
      log "WARNING: could not store $name in SSM"
    fi
    rm -f "$tmp"
  done
  rm -f "$raw"
  if [ "$stored" -gt 0 ]; then
    echo "$new_sum" >"$sum_file"
    log "stored $stored Airbyte credential value(s) under $CREDENTIALS_PREFIX (SecureString)"
  fi
}

# --- actions -----------------------------------------------------------------------
do_up() {
  require_config
  local state installed_marker desired
  state=$(node_state)
  desired=$(desired_marker)
  installed_marker=$(cat "$(marker_file)" 2>/dev/null || true)
  if [ "$state" = missing ] || [ "$installed_marker" != "$desired" ]; then
    log "Airbyte not installed or configuration changed (node=$state); installing"
    do_install
  elif [ "$state" != "true" ]; then
    log "starting existing kind node $KIND_NODE"
    "$DOCKER" start "$KIND_NODE" >/dev/null
  fi
  if ! wait_healthy "$UP_HEALTH_WAIT"; then
    log "Airbyte API not answering after the kind node started; re-running abctl local install (keeps data)"
    do_install
    wait_healthy "$UP_HEALTH_WAIT" || {
      log "ERROR: Airbyte API still not answering"
      return 1
    }
  fi
  admin_setup || true
  credentials_sync || true
}

do_down() {
  if [ "$(node_state)" != "true" ]; then
    log "kind node $KIND_NODE is not running"
    return 0
  fi
  local waited=0 running
  while [ "$waited" -lt "$SYNC_DRAIN_SECONDS" ]; do
    running=$(running_syncs)
    if [ "${running:-0}" -eq 0 ]; then
      break
    fi
    log "waiting for $running running sync pod(s) to finish (${waited}/${SYNC_DRAIN_SECONDS}s)"
    sleep "$POLL"
    waited=$((waited + POLL))
  done
  log "stopping kind node $KIND_NODE (docker stop -t $STOP_TIMEOUT)"
  "$DOCKER" stop -t "$STOP_TIMEOUT" "$KIND_NODE" >/dev/null
}

do_start() {
  if "$SHUTDOWN" -c >/dev/null 2>&1; then
    log "cancelled pending OS shutdown (first-boot guard); the session schedule owns auto-stop"
  fi
  "$SYSTEMCTL" cat "$UNIT" >/dev/null 2>&1 || {
    echo "airbyte-lab-services: $UNIT is not installed; run the bootstrap (lab.py configure)" >&2
    exit 3
  }
  if ! "$SYSTEMCTL" is-active --quiet "$UNIT"; then
    log "starting $UNIT"
    "$SYSTEMCTL" reset-failed "$UNIT" >/dev/null 2>&1 || true
    # The oneshot unit returns when `up` finished (install can take minutes).
    if ! "$TIMEOUT" "$WAIT" "$SYSTEMCTL" start "$UNIT"; then
      log "ERROR: $UNIT did not start within ${WAIT}s; last log lines:"
      "$JOURNALCTL" -u "$UNIT" -n 50 --no-pager 2>/dev/null || true
      exit 4
    fi
  fi
  if wait_healthy "$START_HEALTH_WAIT"; then
    return 0
  fi
  log "ERROR: Airbyte API does not answer on port $PORT"
  "$JOURNALCTL" -u "$UNIT" -n 50 --no-pager 2>/dev/null || true
  exit 4
}

do_stop() {
  if ! "$SYSTEMCTL" is-active --quiet "$UNIT" && [ "$(node_state)" != "true" ]; then
    log "Airbyte is already stopped"
    return 0
  fi
  log "stopping $UNIT (graceful, up to ${WAIT}s)"
  if "$TIMEOUT" "$WAIT" "$SYSTEMCTL" stop "$UNIT"; then
    log "$UNIT stopped"
  else
    log "WARNING: $UNIT did not stop within ${WAIT}s"
  fi
  if [ "$(node_state)" = "true" ]; then
    log "WARNING: kind node still running; docker kill $KIND_NODE"
    "$DOCKER" kill "$KIND_NODE" >/dev/null 2>&1 || {
      log "ERROR: docker kill failed"
      exit 1
    }
  fi
}

do_status() {
  echo "unit: $UNIT $("$SYSTEMCTL" is-active "$UNIT" 2>/dev/null || true)"
  echo "kind node: $KIND_NODE running=$(node_state)"
  echo "installed: $(cat "$(marker_file)" 2>/dev/null || echo none)"
  if healthy; then
    echo "health: OK (port $PORT)"
  else
    echo "health: not responding (port $PORT)"
  fi
  echo "running sync pods: $(running_syncs)"
  "$TIMEOUT" 10 df -hP "$DATA_MOUNT" 2>/dev/null | tail -n 1 | awk '{print "data volume: " $6 " used " $3 " of " $2 " (" $5 ")"}' || true
}

case "$ACTION" in
  up) do_up ;;
  down) do_down ;;
  start) do_start ;;
  stop) do_stop ;;
  install) do_install ;;
  setup-admin)
    require_config
    if [ -z "$ADMIN_EMAIL" ]; then
      echo "airbyte-lab-services: ADMIN_EMAIL is not configured (Terraform variable admin_email)" >&2
      exit 3
    fi
    admin_setup
    credentials_sync
    ;;
  credentials-sync) credentials_sync ;;
  status) do_status ;;
  health)
    if healthy; then
      echo "OK"
    else
      echo "Airbyte is not responding on port $PORT" >&2
      exit 1
    fi
    ;;
esac
