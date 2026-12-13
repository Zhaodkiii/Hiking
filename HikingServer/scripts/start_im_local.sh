#!/usr/bin/env bash
# Standalone local IM services for the PyCharm development server.
set -euo pipefail
cd "$(dirname "$0")/.."
python="${VENV_PYTHON:-$PWD/.venv/bin/python}"
"$python" scripts/runtime.py check-broker
"$python" scripts/runtime.py start im_worker
