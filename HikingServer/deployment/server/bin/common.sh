#!/usr/bin/env bash
set -euo pipefail
umask 077
export HIKING_BASE=/opt/hiking
bin="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
release="$(cd "$bin/../../.." && pwd -P)"
export HIKING_RELEASE="${release##*/}"
[[ "$release" == "$HIKING_BASE/releases/$HIKING_RELEASE" && "$HIKING_RELEASE" =~ ^[0-9]{8}_[0-9]{6}_[a-f0-9]+_[0-9]+$ ]] ||
  { echo 'Run from a Hiking release directory' >&2; exit 2; }
envfile="$HIKING_BASE/shared/.deploy.env"
[[ -s "$envfile" && "$(stat -c %a "$envfile")" == 600 ]] ||
  { echo 'Missing /opt/hiking/shared/.deploy.env or permissions are not 0600' >&2; exit 2; }
compose() {
  docker compose -p hiking --env-file "$envfile" -f "$bin/../docker-compose.yml" "$@"
}
lock_release() {
  exec 9>"$HIKING_BASE/.deploy.lock"
  flock -n 9 || { echo 'Another operation is running' >&2; exit 1; }
}
manage() { compose run --rm -T web python manage.py "$@"; }
snapshot() {
  mkdir -p "$HIKING_BASE/shared/backups"
  local file="$HIKING_BASE/shared/backups/$(date -u +%Y%m%d_%H%M%S)_$$.sql.gz"
  if compose run --rm -T web sh -ec '
    export MYSQL_PWD="$DB_PASSWORD"
    exec mariadb-dump --no-defaults --single-transaction --quick --no-tablespaces --skip-lock-tables \
      --host="$DB_HOST" --port="$DB_PORT" --user="$DB_USER" --databases "$DB_NAME"
  ' | gzip > "$file.part" && gzip -t "$file.part"; then
    mv "$file.part" "$file"
    echo "Backup complete: $file"
  else
    rm -f "$file.part"
    echo "Backup failed" >&2
    return 1
  fi
}
activate() {
  compose up -d --wait --wait-timeout 180
  ln -s "$release" "$HIKING_BASE/.current.$$"
  mv -Tf "$HIKING_BASE/.current.$$" "$HIKING_BASE/current"
  compose ps
}
ledger='from django.db import connection
from django.db.migrations.recorder import MigrationRecorder
for app, name in sorted(MigrationRecorder(connection).applied_migrations()):
    print(app, name)'
