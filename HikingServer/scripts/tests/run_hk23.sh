#!/usr/bin/env bash
# Usage: bash scripts/tests/run_hk23.sh [simulator UUID] [derived data folder]
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
server="$PWD"
python="$server/.venv/bin/python"
device="${1:-$(xcrun simctl list devices booted | awk -F '[()]' '/iPhone.*Booted/{print $2; exit}')}"
if [[ -z "$device" ]]; then
    echo "请启动 iPhone 模拟器或指定模拟器 UUID。" >&2
    exit 2
fi
derived="${2:-$HOME/Library/Developer/Xcode/DerivedData/HikingHK23}"
destination="platform=iOS Simulator,id=$device"
"$python" manage.py test hiking_records hiking_routes --settings=hiking_server.test_settings
cd ../HikingApp
xcodebuild -project HikingApp.xcodeproj -scheme HikingApp -destination "$destination" \
    -derivedDataPath "$derived" -jobs 4 build-for-testing
products="$(cd "$derived/Build/Products" && pwd)"
# Keep __TESTROOT__ pointing at the built binaries. Never modify the project's runner.
work="$(mktemp -d "$products/hk23.XXXXXXXX")"
runner="$work.xctestrun"
fixture=""
cleanup_hk23() {
    if [[ -n "$fixture" ]]; then
        kill "$fixture" 2>/dev/null || true
        wait "$fixture" 2>/dev/null || true
    fi
    rm -f "$runner" "$work/env.json" "$work/server.log"
    rmdir "$work"
}
trap cleanup_hk23 EXIT
"$python" "$server/scripts/tests/publication_fixture.py" "$work/env.json" >"$work/server.log" 2>&1 &
fixture=$!
for ((i=0; i<300; i++)); do
    if grep -q '^Fixture ready' "$work/server.log"; then break; fi
    if ! kill -0 "$fixture" 2>/dev/null; then break; fi
    sleep .1
done
if ! grep -q '^Fixture ready' "$work/server.log"; then
    tail -20 "$work/server.log" >&2
    exit 1
fi
"$python" - "$products" "$work/env.json" "$runner" <<'PY'
import json, pathlib, plistlib, sys
products, env, runner = map(pathlib.Path, sys.argv[1:])
source = max(products.glob("HikingApp_*.xctestrun"), key=lambda p: p.stat().st_mtime)
plan = plistlib.loads(source.read_bytes())
target = plan["TestConfigurations"][0]["TestTargets"][0]
target.setdefault("EnvironmentVariables", {}).update(json.loads(env.read_text()))
runner.write_bytes(plistlib.dumps(plan))
PY
xcodebuild test-without-building -xctestrun "$runner" -destination "$destination" -parallel-testing-enabled NO
for stage in "waiting_source 6" "waiting_source 7" "waiting_media 6" "waiting_media 7" "published 5 markers"; do
    grep "^$stage" "$work/server.log"
done
