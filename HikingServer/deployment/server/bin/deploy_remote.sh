#!/usr/bin/env bash
set -euo pipefail
[[ "${RELEASE_TARGET_IP:-}" == 39.106.39.110 && -z "${RESET_DATABASE_NAME:-}" ]] || exit 2
source "$(dirname "$0")/common.sh"
lock_release
[[ -s "$release/frontend-dist/index.html" ]] || exit 2
mkdir -p "$HIKING_BASE"/shared/{logs,media,staticfiles,credentials/apns,credentials/google}
compose config --quiet
compose build web
manage check --deploy --fail-level WARNING
manage check --database default
manage makemigrations --check --dry-run
manage check_push
manage shell -c 'from django.conf import settings; import redis
for url in (settings.CELERY_BROKER_URL, settings.CELERY_RESULT_BACKEND, settings.IM_REDIS_URL):
    redis.Redis.from_url(url, socket_timeout=5, socket_connect_timeout=5).ping()'
snapshot
manage migrate --noinput
manage check_im_schema
manage collectstatic --noinput
manage shell --verbosity 0 -c "$ledger" > "$release/migrations.plan"
activate
echo "Hiking release ready: $HIKING_RELEASE"
