#!/usr/bin/env bash
# dremio-lab-run: ExecStart of dremio.service on the Dremio lab node.
#
# Runs the digest-pinned Dremio OSS image in the foreground with host networking
# and the persistent data volume, sizing JVM heap/direct memory from the
# instance RAM at every start (so a new instance_type needs no reconfiguration).
# Installed to /usr/local/bin/dremio-lab-run by the bootstrap (templates/bootstrap.sh.tftpl).
#
#   dremio-lab-run           pull the image if missing, then exec docker run
#   dremio-lab-run --print   print the memory plan and docker arguments only
#
# Exit codes: 0 ok (--print), 2 usage, 3 precondition failed (config, data
# volume not mounted, not enough memory), 1 other failure. In run mode the
# process becomes `docker run` and its exit code is Dremio's.
#
# Environment overrides (tests): DREMIO_LAB_ENV, DREMIO_LAB_MEMINFO, DOCKER_BIN,
# MOUNTPOINT_BIN.
set -euo pipefail

ENV_FILE=${DREMIO_LAB_ENV:-/etc/dremio-lab/dremio.env}
MEMINFO=${DREMIO_LAB_MEMINFO:-/proc/meminfo}
DOCKER=${DOCKER_BIN:-docker}
MOUNTPOINT=${MOUNTPOINT_BIN:-mountpoint}

# UID/GID of the "dremio" user inside dremio/dremio-oss (useradd --uid 999).
DREMIO_UID=999

log() {
  printf '[dremio-lab-run] %s\n' "$*" >&2
}

fail() {
  log "ERROR: $2"
  exit "$1"
}

MODE=run
case "${1:-}" in
  "") ;;
  --print) MODE=print ;;
  *)
    echo "usage: dremio-lab-run [--print]" >&2
    exit 2
    ;;
esac

# Read KEY=VALUE lines without executing the file.
IMAGE=""
DATA_MOUNT=""
HEAP_MB=""
DIRECT_MB=""
CONTAINER_NAME="dremio"
STOP_TIMEOUT="120"
[ -r "$ENV_FILE" ] || fail 3 "config file $ENV_FILE not found; run the bootstrap (lab.py configure)"
while IFS='=' read -r key value; do
  case "$key" in
    DREMIO_IMAGE) IMAGE=$value ;;
    DATA_MOUNT) DATA_MOUNT=$value ;;
    HEAP_MB) HEAP_MB=$value ;;
    DIRECT_MB) DIRECT_MB=$value ;;
    CONTAINER_NAME) CONTAINER_NAME=$value ;;
    STOP_TIMEOUT) STOP_TIMEOUT=$value ;;
  esac
done <"$ENV_FILE"

[ -n "$IMAGE" ] || fail 3 "DREMIO_IMAGE is empty in $ENV_FILE"
[ -n "$DATA_MOUNT" ] || fail 3 "DATA_MOUNT is empty in $ENV_FILE"
for n in "$HEAP_MB" "$DIRECT_MB" "$STOP_TIMEOUT"; do
  case "$n" in
    *[!0-9]*) fail 3 "non-numeric memory/timeout value '$n' in $ENV_FILE" ;;
  esac
done
if { [ -n "$HEAP_MB" ] && [ -z "$DIRECT_MB" ]; } || { [ -z "$HEAP_MB" ] && [ -n "$DIRECT_MB" ]; }; then
  fail 3 "set both HEAP_MB and DIRECT_MB, or neither"
fi

# Never let Dremio write its metadata to the root disk: the data volume must be mounted.
if ! "$MOUNTPOINT" -q "$DATA_MOUNT"; then
  fail 3 "$DATA_MOUNT is not a mounted volume; refusing to start Dremio"
fi

# --- memory plan -------------------------------------------------------------------
total_kb=$(awk '/^MemTotal:/ {print $2}' "$MEMINFO")
[ -n "$total_kb" ] || fail 3 "cannot read MemTotal from $MEMINFO"
total_mb=$((total_kb / 1024))

if [ -n "$HEAP_MB" ]; then
  heap_mb=$HEAP_MB
  direct_mb=$DIRECT_MB
  source_desc="fixed (terraform dremio_memory)"
  if [ $((heap_mb + direct_mb + 1024)) -gt "$total_mb" ]; then
    fail 3 "heap ${heap_mb} MiB + direct ${direct_mb} MiB leaves less than 1 GiB of ${total_mb} MiB for the OS"
  fi
else
  # Reserve max(2 GiB, 1/8 RAM) for the OS, Docker and page cache; heap is 1/4
  # of the rest within 2-16 GiB (Dremio caps coordinator heap at 16 GiB);
  # direct memory (query execution) gets the remainder.
  reserve_mb=$((total_mb / 8))
  [ "$reserve_mb" -ge 2048 ] || reserve_mb=2048
  usable_mb=$((total_mb - reserve_mb))
  [ "$usable_mb" -ge 6144 ] || fail 3 "only ${total_mb} MiB RAM; Dremio needs an instance with at least 16 GiB"
  heap_mb=$((usable_mb / 4))
  [ "$heap_mb" -ge 2048 ] || heap_mb=2048
  [ "$heap_mb" -le 16384 ] || heap_mb=16384
  direct_mb=$((usable_mb - heap_mb))
  source_desc="auto (RAM ${total_mb} MiB, reserve ${reserve_mb} MiB)"
fi

DATA_DIR="$DATA_MOUNT/dremio"
LOG_DIR="$DATA_MOUNT/log"
# Host networking inherits the node hostname, which may not have a DNS record
# after bootstrap renames the EC2 node. Java resolves its own hostname at startup.
# Give this single-node container an explicit hostname and local hosts entry.
NODE_HOSTNAME=$(hostname)

DOCKER_ARGS=(
  run --rm
  --name "$CONTAINER_NAME"
  --network host
  --hostname "$NODE_HOSTNAME"
  --add-host "$NODE_HOSTNAME:127.0.0.1"
  --log-driver journald
  --ulimit nofile=65536:65536
  --stop-timeout "$STOP_TIMEOUT"
  --user "$DREMIO_UID:$DREMIO_UID"
  -v "$DATA_DIR:/opt/dremio/data"
  -v "$LOG_DIR:/var/log/dremio"
  -e "DREMIO_MAX_HEAP_MEMORY_SIZE_MB=$heap_mb"
  -e "DREMIO_MAX_DIRECT_MEMORY_SIZE_MB=$direct_mb"
  -e "DREMIO_JAVA_SERVER_EXTRA_OPTS=-Dpaths.dist=file:///opt/dremio/data/dist"
  "$IMAGE"
)

log "memory: heap=${heap_mb} MiB direct=${direct_mb} MiB, ${source_desc}"

if [ "$MODE" = print ]; then
  printf 'HEAP_MB=%s\nDIRECT_MB=%s\n' "$heap_mb" "$direct_mb"
  printf '%s\n' "${DOCKER_ARGS[@]}"
  exit 0
fi

# --- run -----------------------------------------------------------------------------
mkdir -p "$DATA_DIR" "$LOG_DIR"
chown "$DREMIO_UID:$DREMIO_UID" "$DATA_DIR" "$LOG_DIR"

if ! "$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1; then
  log "image $IMAGE not present; pulling"
  pulled=0
  for attempt in 1 2 3; do
    if "$DOCKER" pull "$IMAGE" >&2; then
      pulled=1
      break
    fi
    log "pull attempt $attempt failed"
    sleep $((attempt * 10))
  done
  [ "$pulled" -eq 1 ] || fail 1 "could not pull $IMAGE"
fi

# A container left over from a crash would block the name.
"$DOCKER" rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

exec "$DOCKER" "${DOCKER_ARGS[@]}"
