#!/bin/bash
# Run from an already built/installed Debug simulator with no other XCTest active.
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?pass a booted iOS simulator UDID}"
export HIKING_CREW_SIM_CACHE="$(xcrun simctl get_app_container "$device" cn.zhaodk.DreamHua data)/Library/Caches"
test -d "$HIKING_CREW_SIM_CACHE"
test ! -e "$HIKING_CREW_SIM_CACHE/crew-loopback.json"
work="$(mktemp -d)"
trap 'rm -f "$work/route.json"; rmdir "$work"' EXIT
export HIKING_CREW_ROUTE="$work/route.json"
.venv/bin/python manage.py shell -c '
import json, os
from django.conf import settings
from hiking_routes.models import TeamSimulation
from simulator.team import plan_trail
assert settings.FIELD_SIMULATOR and settings.DATABASES["default"]["NAME"] == "hiking_local"
team = TeamSimulation.objects.filter(plan__title="武功山徒步计划", enabled=True).latest("pk")
trail = plan_trail(team.plan)
with open(os.environ["HIKING_CREW_ROUTE"], "w") as f:
    json.dump([[p["lon"],p["lat"]] for p in (trail.point(i*trail.length/2000) for i in range(2001))], f)
'
# Concurrent requests need separate SQLite connections, including the photo endpoint.
DJANGO_SETTINGS_MODULE=hiking_server.test_settings .venv/bin/python -c '
import os
from django.conf import settings
from django.core.management import execute_from_command_line
settings.DATABASES["default"]["TEST"] = {"NAME": os.environ["HIKING_CREW_ROUTE"] + ".sqlite"}
execute_from_command_line(["manage.py", "test", "hiking_routes.test_team_simulator.TeamTests.test_ios_completion_bridge"])
' &
bridge=$!
for _ in {1..150}; do
    if test -s "$HIKING_CREW_SIM_CACHE/crew-loopback.json"; then break; fi
    kill -0 "$bridge"
    sleep 0.2
done
test -s "$HIKING_CREW_SIM_CACHE/crew-loopback.json"
cd ../HikingApp
xcodebuild -project HikingApp.xcodeproj -scheme HikingApp -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO -only-testing:HikingAppTests/HikingReplayTests/testCrewCompletionWithSimulator \
    test-without-building
wait "$bridge"
