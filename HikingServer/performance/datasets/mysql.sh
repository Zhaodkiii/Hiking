#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "$(df -Pk /tmp | awk 'END{print $4}')" -lt 2097152 ]; then
  echo 'Need 2 GiB free for disposable MySQL' >&2
  exit 1
fi
dir=$(mktemp -d /tmp/hike-perf.XXXXXXXX)
export PERF_SOCKET="$dir/mysql.sock"
mysqld --no-defaults --initialize-insecure --datadir="$dir/data" >"$dir/init.log" 2>&1 || { tail "$dir/init.log"; exit 1; }
mysqld --no-defaults --datadir="$dir/data" --socket="$PERF_SOCKET" --skip-networking --mysqlx=OFF --skip-log-bin --innodb-buffer-pool-size=128M --pid-file="$dir/pid" >"$dir/server.log" 2>&1 &
pid=$!
cleanup() {
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" || true
  rm -rf -- "$dir"
}
trap cleanup EXIT
for attempt in {1..40}; do [ -S "$PERF_SOCKET" ] && break; sleep 1; done
mysql --no-defaults -uroot -S "$PERF_SOCKET" -e 'CREATE DATABASE hike_perf CHARACTER SET utf8mb4'
.venv/bin/python -u performance/datasets/scale.py "$@"
