#!/bin/bash
# Three existing, booted simulators with the Debug build installed. No mocked HTTP or OSS.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$#" = 3 || { echo "pass three booted simulator UDIDs"; exit 2; }
: "${CREW_XCTESTRUN:?set CREW_XCTESTRUN to the freshly built HikingApp .xctestrun path}"
test -f "$CREW_XCTESTRUN"
out=$(mktemp -d)
echo "Results: $out"
export CREW_DEVICES="$*"
cleanup() {
    for device in "$@"; do
        xcrun simctl location "$device" clear || true
        data=$(xcrun simctl get_app_container "$device" cn.zhaodk.DreamHua data) || continue
        rm -f "$data/Library/Caches/crew-device.json"
    done
}
trap 'cleanup "$@"' EXIT
for device in "$@"; do
    xcrun simctl privacy "$device" grant location-always cn.zhaodk.DreamHua
done
.venv/bin/python manage.py shell < scripts/crew_devices.py
pids=()
for device in "$@"; do
    xcodebuild test-without-building -xctestrun "$CREW_XCTESTRUN" \
        -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
        -only-testing:HikingAppTests/HikingReplayTests/testThreeDeviceRecording >"$out/$device.log" 2>&1 &
    pids+=("$!")
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
for device in "$@"; do
    grep 'CREW_METRICS' "$out/$device.log" || status=1
    data=$(xcrun simctl get_app_container "$device" cn.zhaodk.DreamHua data)
    cp "$data/Library/Caches/crew-evidence.png" "$out/$device.png" || status=1
done
exit "$status"
