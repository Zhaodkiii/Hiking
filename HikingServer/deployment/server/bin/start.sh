#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
lock_release
compose up -d --wait --wait-timeout 180
