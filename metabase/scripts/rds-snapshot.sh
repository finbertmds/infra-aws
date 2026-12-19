#!/usr/bin/env bash
# Manual pre-deploy RDS snapshot with pruning. Reads names from Terraform outputs.
# Usage: scripts/rds-snapshot.sh <dev|prod> [label]
set -euo pipefail

ENV="${1:?dev or prod}"
LABEL="${2:-predeploy}"
case "$ENV" in dev | prod) ;; *) echo "ENV must be dev or prod" >&2; exit 2 ;; esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF="terraform -chdir=$ROOT/environments/$ENV"
DB=$($TF output -raw rds_identifier)
KEEP=$($TF output -raw manual_snapshot_retention_count)
REGION=$($TF output -raw aws_region)
ID="$DB-$LABEL-$(date -u +%Y%m%d-%H%M%S)"

echo "Creating snapshot $ID"
aws rds create-db-snapshot --region "$REGION" --db-instance-identifier "$DB" --db-snapshot-identifier "$ID" \
  --tags Key=Purpose,Value=pre-deploy >/dev/null
aws rds wait db-snapshot-available --region "$REGION" --db-snapshot-identifier "$ID"
echo "ok:   $ID available"

old=()
while IFS= read -r line; do [[ -n "$line" ]] && old+=("$line"); done < <(aws rds describe-db-snapshots --region "$REGION" --db-instance-identifier "$DB" --snapshot-type manual \
  --query "sort_by(DBSnapshots[?starts_with(DBSnapshotIdentifier, '$DB-$LABEL-')], &SnapshotCreateTime)[].DBSnapshotIdentifier" \
  --output text | tr '\t' '\n')
excess=$((${#old[@]} - KEEP))
for ((i = 0; i < excess; i++)); do
  echo "Pruning ${old[$i]}"
  aws rds delete-db-snapshot --region "$REGION" --db-snapshot-identifier "${old[$i]}" >/dev/null
done
