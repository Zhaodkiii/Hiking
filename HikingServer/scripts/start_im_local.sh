#!/usr/bin/env bash
# Standalone local IM services for the PyCharm development server.
set -euo pipefail
cd "$(dirname "$0")/.."
python="${VENV_PYTHON:-$PWD/.venv/bin/python}"
port="$("$python" -c 'from dotenv import dotenv_values; print(dotenv_values(".env").get("IM_LOCAL_REDIS_PORT",""))')"
if [[ -n "$port" ]]; then
  [[ "$port" =~ ^[0-9]+$ ]] || exit 1
  mkdir -p run logs
  if ! redis-cli -h 127.0.0.1 -p "$port" ping 2>/dev/null | grep -qx PONG; then
    command -v redis-cli >/dev/null
    redis-server --bind 127.0.0.1 --port "$port" --save '' --appendonly no --daemonize yes \
      --dir "$PWD/run" --pidfile "$PWD/run/im_redis.pid" --logfile "$PWD/logs/im-redis.log"
  fi
  for attempt in {1..30}; do
    if redis-cli -h 127.0.0.1 -p "$port" ping 2>/dev/null | grep -qx PONG; then break; fi
    sleep 0.1
  done
  "$python" - "$port" <<'PY'
import sys
from dotenv import dotenv_values
from redis import Redis
port = int(sys.argv[1])
r = Redis(host="127.0.0.1", port=port)
if (dotenv_values(".env").get("IM_REDIS_URL") != f"redis://127.0.0.1:{port}/0" or
        r.config_get("save", "appendonly") != {"appendonly":"no", "save":""}):
    raise SystemExit("Check the local IM Redis URL and persistence settings")
PY
fi
[[ "${1:-}" != "--redis-only" ]] || exit 0
"$python" scripts/runtime.py check-broker
"$python" scripts/runtime.py start im_worker
