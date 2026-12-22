#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
echo "$release"
compose ps --all
df -h "$HIKING_BASE"
