#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
stamp=$(date +%Y%m%d-%H%M%S)
dest="backups/$stamp"
mkdir -p "$dest"
docker compose exec -T gitlab gitlab-backup create STRATEGY=copy
container=$(docker compose ps -q gitlab)
latest=$(docker compose exec -T gitlab sh -c 'ls -1t /var/opt/gitlab/backups/*_gitlab_backup.tar | head -n 1' | tr -d '\r')
docker cp "$container:$latest" "$dest/"
docker compose exec -T gitlab tar -C /etc/gitlab -czf - . > "$dest/gitlab-config.tar.gz"
docker compose exec -T runner tar -C /etc/gitlab-runner -czf - . > "$dest/runner-config.tar.gz"
cp compose.yaml .env "$dest/"
cp .secrets/root_password "$dest/initial-root-password"
printf 'Backup: %s\n' "$dest"
