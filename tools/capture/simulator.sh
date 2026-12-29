#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
mkdir -p .local/simulator
dd="$root/.local/simulator/build"
name="Hiking Capture"
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys;print(next((s["udid"] for arr in json.load(sys.stdin)["devices"].values() for s in arr if s["name"]==sys.argv[1]),""))' "$name")
if [[ -z "$device" ]];then
 device=$(xcrun simctl create "$name" "${CAPTURE_DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro}" "${CAPTURE_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-2}")
fi
echo "$device" > .local/simulator/udid
xcrun simctl boot "$device" 2>/dev/null || xcrun simctl list devices booted | grep -F "$device"
trap 'xcrun simctl status_bar "$device" clear >/dev/null 2>&1 || true; xcrun simctl shutdown "$device" >/dev/null 2>&1 || true' EXIT
xcodebuild -project HikingApp/HikingApp.xcodeproj -scheme HikingApp -configuration Debug -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$dd" CODE_SIGNING_ALLOWED=NO build >.local/simulator/build.log 2>&1 || { tail -45 .local/simulator/build.log; exit 1; }
xcrun simctl bootstatus "$device" -b
app="$dd/Build/Products/Debug-iphonesimulator/HikingApp.app"
xcrun simctl install "$device" "$app"
python3 tools/capture/shots.py "$device" "$app"
