#!/usr/bin/env bash
# Deploy (or roll back) one environment to an image digest.
#
#   scripts/deploy.sh <dev|prod> <sha256:digest> [--skip-migrations] [--skip-web]
#
# Order:
#   1. run bootstrap-db and migrate as one-off ECS tasks with the NEW image
#      (task definition copied from Terraform's, image swapped); stop on exit != 0
#   2. write the digest to SSM (/<project>/<env>/image-digest)  <- source of truth
#   3. terraform apply: task definitions/services pick the digest from SSM
#   4. wait for services to become stable (circuit breaker rolls back failures)
#   5. upload the SPA (web/dist) and invalidate index.html
#
# Rollback = run again with a previous digest and --skip-migrations (migrations
# are expand/contract, so the previous image works with the newer schema).
#
# Needs: aws cli v2, terraform, jq; AWS credentials for the env's deploy role;
# infra/environments/<env>/backend.hcl and terraform.tfvars (CI writes them from
# file variables). Nothing here prints secret values.
set -euo pipefail

ENV="${1:?usage: deploy.sh <dev|prod> <sha256:digest> [--skip-migrations] [--skip-web]}"
DIGEST="${2:?image digest (sha256:...) required}"
shift 2
SKIP_MIGRATIONS=false
SKIP_WEB=false
for arg in "$@"; do
  case "$arg" in
    --skip-migrations) SKIP_MIGRATIONS=true ;;
    --skip-web) SKIP_WEB=true ;;
    *) echo "unknown option $arg" >&2; exit 2 ;;
  esac
done
[[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "bad digest: $DIGEST" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF_DIR="$ROOT/infra/environments/$ENV"
TF=(terraform -chdir="$TF_DIR")

"${TF[@]}" init -input=false -backend-config=backend.hcl >/dev/null
OUT="$("${TF[@]}" output -json)"
o() { jq -r "$1" <<<"$OUT"; }

CLUSTER="$(o .cluster_name.value)"
PARAM="$(o .image_digest_parameter.value)"
REPO="$(o .deployed_image.value | cut -d@ -f1)"
SUBNETS="$(o '.app_subnet_ids.value | join(",")')"
SG="$(o .migrate_security_group_id.value)"
IMAGE="$REPO@$DIGEST"
echo "deploy $ENV -> $IMAGE"

run_oneoff() { # family-key
  local family new_td task exit_code
  family="$(o ".task_definition_families.value[\"$1\"]")"
  new_td="$(aws ecs describe-task-definition --task-definition "$family" --query taskDefinition --output json |
    jq --arg img "$IMAGE" --arg fam "$family-oneoff" '
      .family = $fam
      | .containerDefinitions |= map(if .name == "app" then .image = $img else . end)
      | del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities,
            .registeredAt, .registeredBy, .deregisteredAt)')"
  local td_arn
  td_arn="$(aws ecs register-task-definition --cli-input-json "$new_td" --query taskDefinition.taskDefinitionArn --output text)"
  task="$(aws ecs run-task --cluster "$CLUSTER" --task-definition "$td_arn" --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SG],assignPublicIp=DISABLED}" \
    --started-by "deploy-$ENV" --query 'tasks[0].taskArn' --output text)"
  echo "  $1: $task"
  aws ecs wait tasks-stopped --cluster "$CLUSTER" --tasks "$task"
  exit_code="$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$task" \
    --query "tasks[0].containers[?name=='app'].exitCode | [0]" --output text)"
  aws ecs deregister-task-definition --task-definition "$td_arn" >/dev/null
  if [[ "$exit_code" != "0" ]]; then
    echo "  $1 failed (exit $exit_code); see CloudWatch log group $(o ".log_groups.value[\"$1\"]")" >&2
    exit 1
  fi
}

if [[ "$SKIP_MIGRATIONS" == false ]]; then
  echo "1/5 database bootstrap + migrations"
  run_oneoff bootstrap-db
  run_oneoff migrate
fi

echo "2/5 record digest in $PARAM"
aws ssm put-parameter --name "$PARAM" --type String --value "$DIGEST" --overwrite >/dev/null

echo "3/5 terraform apply"
"${TF[@]}" apply -input=false -auto-approve

echo "4/5 wait for services"
# No mapfile: macOS ships bash 3.2.
SERVICE_NAMES="$("${TF[@]}" output -json service_names | jq -r '.[]')"
SERVICES=()
while IFS= read -r name; do
  [[ -z "$name" ]] || SERVICES+=("$name")
done <<<"$SERVICE_NAMES"
if ((${#SERVICES[@]})); then
  aws ecs wait services-stable --cluster "$CLUSTER" --services "${SERVICES[@]}"
fi

if [[ "$SKIP_WEB" == false && -d "$ROOT/web/dist" ]]; then
  echo "5/5 SPA upload"
  BUCKET="$("${TF[@]}" output -raw spa_bucket)"
  DIST="$("${TF[@]}" output -raw cloudfront_distribution_id)"
  aws s3 sync "$ROOT/web/dist/assets" "s3://$BUCKET/assets" --cache-control "public,max-age=31536000,immutable"
  aws s3 sync "$ROOT/web/dist" "s3://$BUCKET" --delete --exclude "assets/*" --cache-control "no-cache"
  aws cloudfront create-invalidation --distribution-id "$DIST" --paths "/index.html" "/" >/dev/null
fi

echo "deployed $IMAGE to $ENV: $("${TF[@]}" output -raw public_base_url)"
