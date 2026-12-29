#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p reports
if [ "$(df -Pk . | awk 'END{print $4}')" -lt 262144 ]; then
  echo 'Need 256 MiB free for test reports' >&2
  exit 1
fi
exec ../.venv/bin/python monitoring/guard.py "${1:-local}" "${2:-smoke}"
