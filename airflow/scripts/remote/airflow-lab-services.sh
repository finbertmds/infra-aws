#!/usr/bin/env bash
# airflow-lab-services: secrets, image, DB migration, start/stop of the Airflow lab
# Docker Compose stack.
#
# Installed to /usr/local/bin/airflow-lab-services by the bootstrap
# (terraform/templates/bootstrap.sh.tftpl). Runs as root.
#
#   airflow-lab-services up                   systemd ExecStart of airflow-lab.service: secrets,
#                                             image, DAG sync, DB migrate (once per version),
#                                             compose up, wait for health
#   airflow-lab-services down                 systemd ExecStop: scheduler/dag-processor/triggerer,
#                                             then worker (warm shutdown, drain), api-server,
#                                             Redis, Postgres last
#   airflow-lab-services start [--timeout N]  used by lab.py: cancel first-boot guard, start unit,
#                                             wait for health
#   airflow-lab-services stop  [--timeout N]  used by the stop automation: bounded graceful stop,
#                                             compose kill as a last resort
#   airflow-lab-services secrets | build | init | sync-dags | status | health
#
# Secrets (Fernet key, JWT secret, API secret key, Postgres/admin passwords) are
# generated once on the node, kept in 0600 files on the data volume and copied
# to SSM SecureString; they are restored from SSM if the files are missing and
# never regenerated or printed. Exit codes: 0 ok, 2 usage, 3 not installed /
# precondition, 4 timeout, 1 other failure.
#
# Environment overrides (tests): AIRFLOW_LAB_ENV, SYSTEMCTL_BIN, DOCKER_BIN, CURL_BIN,
# SHUTDOWN_BIN, JOURNALCTL_BIN, TIMEOUT_BIN, AWS_BIN, OPENSSL_BIN, PYTHON_BIN,
# MOUNTPOINT_BIN, CHOWN_BIN, AIRFLOW_LAB_POLL_INTERVAL, AIRFLOW_LAB_UP_HEALTH_WAIT.
set -euo pipefail

ENV_FILE=${AIRFLOW_LAB_ENV:-/airflow-data/compose/.env}
SYSTEMCTL=${SYSTEMCTL_BIN:-systemctl}
DOCKER=${DOCKER_BIN:-docker}
CURL=${CURL_BIN:-curl}
SHUTDOWN=${SHUTDOWN_BIN:-shutdown}
JOURNALCTL=${JOURNALCTL_BIN:-journalctl}
TIMEOUT=${TIMEOUT_BIN:-timeout}
AWS=${AWS_BIN:-aws}
OPENSSL=${OPENSSL_BIN:-openssl}
PYTHON=${PYTHON_BIN:-python3}
MOUNTPOINT=${MOUNTPOINT_BIN:-mountpoint}
CHOWN=${CHOWN_BIN:-chown}
POLL=${AIRFLOW_LAB_POLL_INTERVAL:-10}
UP_HEALTH_WAIT=${AIRFLOW_LAB_UP_HEALTH_WAIT:-600}
UNIT=airflow-lab.service
SECRET_KEYS="fernet-key jwt-secret api-secret-key postgres-password admin-password"

usage() {
  echo "usage: airflow-lab-services up|down|start|stop|secrets|build|init|sync-dags|status|health [--timeout SECONDS]" >&2
  exit 2
}

log() {
  printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

ACTION=${1:-}
[ -n "$ACTION" ] || usage
shift
WAIT=900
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
  up | down | start | stop | secrets | build | init | sync-dags | status | health) ;;
  *) usage ;;
esac

# --- configuration (Compose .env: KEY=VALUE, never executed) ------------------------
DATA=""
IMAGE=""
BASE_IMAGE=""
AIRFLOW_VERSION=""
CONSTRAINTS_URL=""
REGION=""
SECRETS_PREFIX=""
DAGS_BUCKET=""
BASE_URL=""
AIRBYTE_API_URL=""
AIRBYTE_CREDENTIALS_PREFIX=""
AIRBYTE_CREDENTIALS_ROLE_ARN=""
STOP_TIMEOUT="60"
TASK_DRAIN="120"
if [ -r "$ENV_FILE" ]; then
  while IFS='=' read -r key value; do
    case "$key" in
      AIRFLOW_LAB_DATA) DATA=$value ;;
      AIRFLOW_LAB_IMAGE) IMAGE=$value ;;
      AIRFLOW_LAB_BASE_IMAGE) BASE_IMAGE=$value ;;
      AIRFLOW_LAB_VERSION) AIRFLOW_VERSION=$value ;;
      AIRFLOW_LAB_CONSTRAINTS_URL) CONSTRAINTS_URL=$value ;;
      AIRFLOW_LAB_REGION) REGION=$value ;;
      AIRFLOW_LAB_SECRETS_PREFIX) SECRETS_PREFIX=$value ;;
      AIRFLOW_LAB_DAGS_BUCKET) DAGS_BUCKET=$value ;;
      AIRFLOW_LAB_BASE_URL) BASE_URL=$value ;;
      AIRFLOW_LAB_AIRBYTE_API_URL) AIRBYTE_API_URL=$value ;;
      AIRFLOW_LAB_AIRBYTE_CREDENTIALS_PREFIX) AIRBYTE_CREDENTIALS_PREFIX=$value ;;
      AIRFLOW_LAB_AIRBYTE_CREDENTIALS_ROLE_ARN) AIRBYTE_CREDENTIALS_ROLE_ARN=$value ;;
      AIRFLOW_LAB_STOP_TIMEOUT) STOP_TIMEOUT=$value ;;
      AIRFLOW_LAB_TASK_DRAIN) TASK_DRAIN=$value ;;
    esac
  done <"$ENV_FILE"
fi
for n in "$STOP_TIMEOUT" "$TASK_DRAIN"; do
  case "$n" in
    '' | *[!0-9]*)
      echo "airflow-lab-services: invalid numeric value '$n' in $ENV_FILE" >&2
      exit 3
      ;;
  esac
done
COMPOSE_DIR=$(dirname "$ENV_FILE")
SECRETS_DIR="$DATA/secrets"

require_config() {
  if [ -z "$DATA" ] || [ -z "$IMAGE" ] || [ -z "$BASE_IMAGE" ] || [ -z "$AIRFLOW_VERSION" ] || [ -z "$REGION" ]; then
    echo "airflow-lab-services: $ENV_FILE is missing or incomplete; run the bootstrap (lab.py configure)" >&2
    exit 3
  fi
  if ! "$MOUNTPOINT" -q "$DATA"; then
    echo "airflow-lab-services: $DATA is not mounted; refusing to run Airflow on the root disk" >&2
    exit 3
  fi
}

compose_args() {
  COMPOSE_ARGS=(compose --project-directory "$COMPOSE_DIR" -f "$COMPOSE_DIR/docker-compose.yaml" --env-file "$ENV_FILE")
}

compose() {
  compose_args
  "$DOCKER" "${COMPOSE_ARGS[@]}" "$@"
}

# --- secrets -------------------------------------------------------------------------
generate_secret() {
  case "$1" in
    fernet-key) "$OPENSSL" rand -base64 32 | tr '+/' '-_' ;;
    admin-password) "$OPENSSL" rand -base64 24 | tr -d '/+=\n' ;;
    *) "$OPENSSL" rand -hex 32 ;;
  esac
}

ensure_secrets() {
  require_config
  mkdir -p "$SECRETS_DIR"
  chmod 0700 "$SECRETS_DIR" 2>/dev/null || true
  local key file value
  for key in $SECRET_KEYS; do
    file="$SECRETS_DIR/$key"
    if [ -s "$file" ]; then
      continue
    fi
    value=""
    if [ -n "$SECRETS_PREFIX" ]; then
      value=$("$AWS" ssm get-parameter --region "$REGION" --name "$SECRETS_PREFIX/$key" --with-decryption \
        --query Parameter.Value --output text 2>/dev/null || true)
    fi
    if [ -n "$value" ] && [ "$value" != "None" ]; then
      (
        umask 077
        printf '%s' "$value" >"$file"
      )
      log "secret $key restored from SSM"
      continue
    fi
    (
      umask 077
      generate_secret "$key" | tr -d '\n' >"$file"
    )
    [ -s "$file" ] || {
      log "ERROR: could not generate secret $key"
      exit 1
    }
    log "secret $key generated"
    if [ -n "$SECRETS_PREFIX" ]; then
      if ! "$AWS" ssm put-parameter --region "$REGION" --name "$SECRETS_PREFIX/$key" --type SecureString \
        --value "file://$file" >/dev/null 2>&1; then
        log "WARNING: could not copy secret $key to SSM; the local file on the data volume stays authoritative"
      fi
    fi
  done
}

airbyte_parameter() {
  "$AWS" ssm get-parameter --region "$REGION" --name "$AIRBYTE_CREDENTIALS_PREFIX/$1" --with-decryption \
    --query Parameter.Value --output text 2>/dev/null || true
}

airbyte_connection_json() {
  # Prints the AIRFLOW_CONN_AIRBYTE_DEFAULT value, or nothing when not configured.
  [ -n "$AIRBYTE_API_URL" ] || return 0
  if [ -z "$AIRBYTE_CREDENTIALS_PREFIX" ]; then
    # Airbyte with auth disabled has no token endpoint (404): without login and
    # password the Airbyte provider calls the API unauthenticated.
    AB_URL="$AIRBYTE_API_URL" "$PYTHON" -c '
import json, os
print(json.dumps({"conn_type": "airbyte", "host": os.environ["AB_URL"]}, separators=(",", ":")))'
    return 0
  fi
  local cid secret session key_id key_secret token
  if [ -n "$AIRBYTE_CREDENTIALS_ROLE_ARN" ]; then
    # Airbyte in another account: temporary credentials, exported only inside the subshells.
    session=$("$AWS" sts assume-role --region "$REGION" --role-arn "$AIRBYTE_CREDENTIALS_ROLE_ARN" \
      --role-session-name airflow-lab --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text 2>/dev/null || true)
    read -r key_id key_secret token <<<"$session" || true
    if [ -z "$token" ]; then
      echo "WARNING: could not assume $AIRBYTE_CREDENTIALS_ROLE_ARN; airbyte_default not configured" >&2
      return 0
    fi
    cid=$(export AWS_ACCESS_KEY_ID="$key_id" AWS_SECRET_ACCESS_KEY="$key_secret" AWS_SESSION_TOKEN="$token" && airbyte_parameter client-id)
    secret=$(export AWS_ACCESS_KEY_ID="$key_id" AWS_SECRET_ACCESS_KEY="$key_secret" AWS_SESSION_TOKEN="$token" && airbyte_parameter client-secret)
  else
    cid=$(airbyte_parameter client-id)
    secret=$(airbyte_parameter client-secret)
  fi
  if [ -z "$cid" ] || [ -z "$secret" ] || [ "$cid" = "None" ] || [ "$secret" = "None" ]; then
    echo "WARNING: Airbyte client credentials not found under $AIRBYTE_CREDENTIALS_PREFIX; airbyte_default not configured (start Airbyte first)" >&2
    return 0
  fi
  AB_URL="$AIRBYTE_API_URL" AB_ID="$cid" AB_SECRET="$secret" "$PYTHON" -c '
import json, os
print(json.dumps({
    "conn_type": "airbyte",
    "host": os.environ["AB_URL"],
    "login": os.environ["AB_ID"],
    "password": os.environ["AB_SECRET"],
    "schema": "/api/public/v1/applications/token",
}, separators=(",", ":")))'
}

render_env_files() {
  require_config
  local pw conn
  pw=$(cat "$SECRETS_DIR/postgres-password")
  conn=$(airbyte_connection_json)
  (
    umask 077
    {
      echo "# Generated by airflow-lab-services from $SECRETS_DIR (0600). Do not edit."
      echo "AIRFLOW__CORE__FERNET_KEY=$(cat "$SECRETS_DIR/fernet-key")"
      echo "AIRFLOW__API_AUTH__JWT_SECRET=$(cat "$SECRETS_DIR/jwt-secret")"
      echo "AIRFLOW__API__SECRET_KEY=$(cat "$SECRETS_DIR/api-secret-key")"
      echo "AIRFLOW__DATABASE__SQL_ALCHEMY_CONN=postgresql+psycopg2://airflow:$pw@postgres/airflow"
      echo "AIRFLOW__CELERY__RESULT_BACKEND=db+postgresql+psycopg2://airflow:$pw@postgres/airflow"
      echo "_AIRFLOW_LAB_ADMIN_PASSWORD=$(cat "$SECRETS_DIR/admin-password")"
      if [ -n "$BASE_URL" ]; then
        echo "AIRFLOW__API__BASE_URL=$BASE_URL"
      fi
      if [ -n "$conn" ]; then
        echo "AIRFLOW_CONN_AIRBYTE_DEFAULT=$conn"
      fi
    } >"$SECRETS_DIR/airflow.env.new"
    {
      echo "POSTGRES_USER=airflow"
      echo "POSTGRES_PASSWORD=$pw"
      echo "POSTGRES_DB=airflow"
    } >"$SECRETS_DIR/postgres.env.new"
  )
  mv "$SECRETS_DIR/airflow.env.new" "$SECRETS_DIR/airflow.env"
  mv "$SECRETS_DIR/postgres.env.new" "$SECRETS_DIR/postgres.env"
  if [ -n "$conn" ]; then
    log "airbyte_default connection configured for $AIRBYTE_API_URL"
  fi
}

# --- image, DB, DAGs ----------------------------------------------------------------
ensure_image() {
  require_config
  if "$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1; then
    return 0
  fi
  log "building $IMAGE from $BASE_IMAGE (pinned providers, constraints $CONSTRAINTS_URL)"
  DOCKER_BUILDKIT=0 "$TIMEOUT" 1800 "$DOCKER" build -q -t "$IMAGE" \
    --build-arg "AIRFLOW_BASE_IMAGE=$BASE_IMAGE" \
    --build-arg "AIRFLOW_VERSION=$AIRFLOW_VERSION" \
    --build-arg "CONSTRAINTS_URL=$CONSTRAINTS_URL" \
    "$COMPOSE_DIR/image" >/dev/null || {
    log "ERROR: image build failed"
    return 1
  }
}

ensure_dirs() {
  mkdir -p "$DATA/dags" "$DATA/logs" "$DATA/plugins" "$DATA/config" "$DATA/postgres" "$DATA/state"
  "$CHOWN" -R 50000:0 "$DATA/dags" "$DATA/logs" "$DATA/plugins" "$DATA/config" 2>/dev/null || true
}

ensure_db() {
  local marker="$DATA/state/db-migrated-$AIRFLOW_VERSION"
  if [ -f "$marker" ]; then
    return 0
  fi
  log "migrating the metadata DB for Airflow $AIRFLOW_VERSION (airflow db migrate; admin created only if missing)"
  compose_args
  if ! "$TIMEOUT" 900 "$DOCKER" "${COMPOSE_ARGS[@]}" run --rm airflow-init; then
    log "ERROR: airflow-init failed"
    return 1
  fi
  touch "$marker"
}

sync_dags() {
  require_config
  [ -n "$DAGS_BUCKET" ] || {
    log "no DAG bucket configured; skipping DAG sync"
    return 0
  }
  mkdir -p "$DATA/dags"
  if "$AWS" s3 sync "s3://$DAGS_BUCKET/dags/" "$DATA/dags/" --region "$REGION" --delete --only-show-errors; then
    "$CHOWN" -R 50000:0 "$DATA/dags" 2>/dev/null || true
  else
    log "WARNING: DAG sync from s3://$DAGS_BUCKET/dags/ failed; keeping the local copy"
  fi
}

# --- health --------------------------------------------------------------------------
healthy() {
  local body
  body=$("$CURL" -fsS --max-time 5 http://127.0.0.1:8080/api/v2/monitor/health 2>/dev/null) || return 1
  printf '%s' "$body" | "$PYTHON" -c '
import json, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
ok = all(data.get(part, {}).get("status") == "healthy" for part in ("metadatabase", "scheduler"))
sys.exit(0 if ok else 1)'
}

wait_healthy() {
  local limit=$1 waited=0
  while :; do
    if healthy; then
      log "Airflow api-server reports metadatabase and scheduler healthy after ${waited}s"
      return 0
    fi
    if [ "$waited" -ge "$limit" ]; then
      return 1
    fi
    sleep "$POLL"
    waited=$((waited + POLL))
  done
}

# --- actions -----------------------------------------------------------------------
do_up() {
  require_config
  ensure_dirs
  ensure_secrets
  render_env_files
  ensure_image
  sync_dags
  ensure_db
  log "docker compose up -d"
  compose up -d --remove-orphans
  wait_healthy "$UP_HEALTH_WAIT" || {
    log "ERROR: Airflow did not become healthy within ${UP_HEALTH_WAIT}s"
    compose ps || true
    return 1
  }
}

do_down() {
  [ -f "$COMPOSE_DIR/docker-compose.yaml" ] || return 0
  log "stopping scheduler, dag-processor and triggerer (no new task is scheduled)"
  compose stop -t "$STOP_TIMEOUT" airflow-scheduler airflow-dag-processor airflow-triggerer || true
  log "stopping Celery worker (warm shutdown: running tasks get up to ${TASK_DRAIN}s)"
  compose stop -t "$TASK_DRAIN" airflow-worker || true
  compose stop -t "$STOP_TIMEOUT" airflow-apiserver || true
  log "stopping Redis and Postgres last"
  compose stop -t "$STOP_TIMEOUT" redis postgres || true
}

do_start() {
  if "$SHUTDOWN" -c >/dev/null 2>&1; then
    log "cancelled pending OS shutdown (first-boot guard); the session schedule owns auto-stop"
  fi
  "$SYSTEMCTL" cat "$UNIT" >/dev/null 2>&1 || {
    echo "airflow-lab-services: $UNIT is not installed; run the bootstrap (lab.py configure)" >&2
    exit 3
  }
  if ! "$SYSTEMCTL" is-active --quiet "$UNIT"; then
    log "starting $UNIT"
    "$SYSTEMCTL" reset-failed "$UNIT" >/dev/null 2>&1 || true
    if ! "$TIMEOUT" "$WAIT" "$SYSTEMCTL" start "$UNIT"; then
      log "ERROR: $UNIT did not start within ${WAIT}s; last log lines:"
      "$JOURNALCTL" -u "$UNIT" -n 50 --no-pager 2>/dev/null || true
      exit 4
    fi
  fi
  if wait_healthy 60; then
    return 0
  fi
  log "ERROR: Airflow is not healthy"
  "$JOURNALCTL" -u "$UNIT" -n 50 --no-pager 2>/dev/null || true
  exit 4
}

do_stop() {
  if ! "$SYSTEMCTL" is-active --quiet "$UNIT" && [ -z "$(compose ps -q 2>/dev/null || true)" ]; then
    log "Airflow is already stopped"
    return 0
  fi
  log "stopping $UNIT (graceful, up to ${WAIT}s)"
  if "$TIMEOUT" "$WAIT" "$SYSTEMCTL" stop "$UNIT"; then
    log "$UNIT stopped"
  else
    log "WARNING: $UNIT did not stop within ${WAIT}s"
  fi
  if [ -n "$(compose ps -q 2>/dev/null || true)" ]; then
    log "WARNING: containers still running; docker compose kill"
    compose kill >/dev/null 2>&1 || {
      log "ERROR: docker compose kill failed"
      exit 1
    }
  fi
}

do_status() {
  echo "unit: $UNIT $("$SYSTEMCTL" is-active "$UNIT" 2>/dev/null || true)"
  echo "image: $IMAGE"
  compose ps --format 'table {{.Service}}\t{{.State}}\t{{.Health}}' 2>/dev/null || echo "compose: not available"
  if healthy; then
    echo "health: OK (metadatabase and scheduler healthy)"
  else
    echo "health: not healthy or not responding"
  fi
  "$TIMEOUT" 10 df -hP "$DATA" 2>/dev/null | tail -n 1 | awk '{print "data volume: " $6 " used " $3 " of " $2 " (" $5 ")"}' || true
}

case "$ACTION" in
  up) do_up ;;
  down) do_down ;;
  start) do_start ;;
  stop) do_stop ;;
  secrets)
    ensure_secrets
    render_env_files
    ;;
  build) ensure_image ;;
  init)
    require_config
    rm -f "$DATA/state/db-migrated-$AIRFLOW_VERSION"
    ensure_db
    ;;
  sync-dags) sync_dags ;;
  status) do_status ;;
  health)
    if healthy; then
      echo "OK"
    else
      echo "Airflow is not healthy (api-server /api/v2/monitor/health)" >&2
      exit 1
    fi
    ;;
esac
