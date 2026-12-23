#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
: "${HIKING_COMPUTE_QUEUE:?Set HIKING_COMPUTE_QUEUE on all producers and workers first}"
exec "${VENV_PYTHON:-.venv/bin/python}" -m celery -A hiking_server worker \
    --hostname='resources@%h' --loglevel=INFO --queues="$HIKING_COMPUTE_QUEUE" \
    --prefetch-multiplier=1 --concurrency="${HIKING_COMPUTE_CONCURRENCY:-1}"
