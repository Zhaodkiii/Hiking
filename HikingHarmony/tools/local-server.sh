#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
export HIKING_FIXTURE_PORT=18291
exec HikingServer/.venv/bin/python -u HikingAndroid/tools/demo_server.py --fixtures --scene
