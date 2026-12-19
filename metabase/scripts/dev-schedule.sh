#!/usr/bin/env bash
# DEV off-hours cost saving. Never runs against prod.
#   scripts/dev-schedule.sh down   # silence alarms, scale ECS to 0, stop RDS
#   scripts/dev-schedule.sh up     # start RDS, scale ECS to the Terraform value, re-enable alarms
# No data is deleted: RDS storage, snapshots, secrets and images are untouched.
set -euo pipefail

ACTION="${1:?up or down}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF="terraform -chdir=$ROOT/environments/dev"

ENVIRONMENT=$($TF output -raw environment)
if [[ "$ENVIRONMENT" != "dev" ]]; then
  echo "Refusing: this script only manages dev (state says $ENVIRONMENT)" >&2
  exit 2
fi

REGION=$($TF output -raw aws_region)
CLUSTER=$($TF output -raw ecs_cluster_name)
SERVICE=$($TF output -raw ecs_service_name)
DB=$($TF output -raw rds_identifier)
ALARMS=()
while IFS= read -r line; do [[ -n "$line" ]] && ALARMS+=("$line"); done < <($TF output -json alarm_names | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)))')
DESIRED="${DEV_DESIRED_COUNT:-1}"

db_status() { aws rds describe-db-instances --region "$REGION" --db-instance-identifier "$DB" --query 'DBInstances[0].DBInstanceStatus' --output text; }

case "$ACTION" in
  down)
    aws cloudwatch disable-alarm-actions --region "$REGION" --alarm-names "${ALARMS[@]}"
    aws ecs update-service --region "$REGION" --cluster "$CLUSTER" --service "$SERVICE" --desired-count 0 >/dev/null
    aws ecs wait services-stable --region "$REGION" --cluster "$CLUSTER" --services "$SERVICE"
    if [[ "$(db_status)" == "available" ]]; then
      aws rds stop-db-instance --region "$REGION" --db-instance-identifier "$DB" >/dev/null
    fi
    echo "dev is down (ECS 0 tasks, RDS stopping). NAT, ALB and storage still bill."
    ;;
  up)
    if [[ "$(db_status)" == "stopped" ]]; then
      aws rds start-db-instance --region "$REGION" --db-instance-identifier "$DB" >/dev/null
    fi
    aws rds wait db-instance-available --region "$REGION" --db-instance-identifier "$DB"
    aws ecs update-service --region "$REGION" --cluster "$CLUSTER" --service "$SERVICE" --desired-count "$DESIRED" >/dev/null
    aws ecs wait services-stable --region "$REGION" --cluster "$CLUSTER" --services "$SERVICE"
    aws cloudwatch enable-alarm-actions --region "$REGION" --alarm-names "${ALARMS[@]}"
    echo "dev is up ($DESIRED task(s))."
    ;;
  *)
    echo "usage: dev-schedule.sh up|down" >&2
    exit 2
    ;;
esac
