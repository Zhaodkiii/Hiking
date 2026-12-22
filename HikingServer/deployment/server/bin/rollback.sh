#!/usr/bin/env bash
set -euo pipefail
id="${1:?Provide a previously validated release ID}"
[[ "$id" =~ ^[0-9]{8}_[0-9]{6}_[a-f0-9]+_[0-9]+$ ]] || exit 2
source "/opt/hiking/releases/$id/deployment/server/bin/common.sh"
lock_release
[[ -s "$release/migrations.plan" && -s "$release/frontend-dist/index.html" ]] || exit 2
docker image inspect "localhost/hiking-backend:$id" >/dev/null
manage check --deploy --fail-level WARNING
manage check --database default
manage check_push
manage check_im_schema
# Compare the live migration ledger, including migrations unknown to the old code.
manage shell --verbosity 0 -c "$ledger" | diff -u "$release/migrations.plan" - ||
  { echo 'Migration history differs. Review DB compatibility before rollback.' >&2; exit 1; }
manage collectstatic --noinput
activate
