#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
lock_release
manage check --deploy --fail-level WARNING
snapshot
