#!/usr/bin/env bash
# Open a local port to the private RDS instance of the dev environment, through
# a running ECS task (SSM port forwarding; no public access, no bastion).
#
#   scripts/db_tunnel.sh [local-port]      default 15432, Ctrl+C closes it
#
# Needs: aws cli v2 + session-manager-plugin, and the service listed in
# exec_services (infra/environments/dev). Other names via env variables:
# AIP_CLUSTER, AIP_DB, AIP_SERVICE, AWS_REGION.
set -euo pipefail

PORT="${1:-15432}"
CLUSTER="${AIP_CLUSTER:-aip-dev}"
DB="${AIP_DB:-$CLUSTER}"
SERVICE="${AIP_SERVICE:-worker}"
export AWS_REGION="${AWS_REGION:-ap-northeast-1}"

[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "bad port: $PORT" >&2; exit 2; }
command -v session-manager-plugin >/dev/null || { echo "session-manager-plugin is not installed" >&2; exit 1; }

DB_HOST="$(aws rds describe-db-instances --db-instance-identifier "$DB" \
  --query 'DBInstances[0].Endpoint.Address' --output text)"

# Newest task whose exec agent is running: "<task arn> <runtime id>"
TARGET=""
TASKS="$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$SERVICE" --query 'taskArns' --output text)"
if [[ -n "$TASKS" && "$TASKS" != "None" ]]; then
  # shellcheck disable=SC2086 # one argument per task ARN
  TARGET="$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks $TASKS --output text --query \
    "reverse(sort_by(tasks[?enableExecuteCommand && lastStatus=='RUNNING'], &createdAt))[].containers[?name=='app' && managedAgents[?name=='ExecuteCommandAgent' && lastStatus=='RUNNING']][].[taskArn, runtimeId]" | head -n 1)"
fi
if [[ -z "$TARGET" || "$TARGET" == "None" ]]; then
  echo "no task of service '$SERVICE' in '$CLUSTER' is ready for ECS Exec." >&2
  echo "Apply with exec_services = [\"$SERVICE\"], then replace the running tasks:" >&2
  echo "  aws ecs update-service --region $AWS_REGION --cluster $CLUSTER --service $SERVICE --force-new-deployment" >&2
  exit 1
fi
read -r TASK_ARN RUNTIME_ID <<<"$TARGET"

echo "localhost:$PORT -> $DB_HOST:5432 (via $SERVICE ${TASK_ARN##*/})"
exec aws ssm start-session \
  --target "ecs:${CLUSTER}_${TASK_ARN##*/}_${RUNTIME_ID}" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "{\"host\":[\"$DB_HOST\"],\"portNumber\":[\"5432\"],\"localPortNumber\":[\"$PORT\"]}"
