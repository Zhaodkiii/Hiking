#!/bin/zsh
set -eu
cd "${0:A:h}"
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
rows=[d for k,ds in json.load(sys.stdin)["devices"].items() if ".iOS-" in k for d in ds if d["name"]=="iPhone 18 Pro" and d.get("isAvailable",False)]
print(next((d["udid"] for d in rows if d["state"]=="Booted"),rows[0]["udid"] if rows else ""))')
if [[ -z "$device" ]]; then
    echo "找不到 iPhone 18 Pro 模拟器"
    exit 1
fi
xcrun simctl bootstatus "$device" -b
if [[ -t 1 ]]; then open "$(xcode-select -p)/Applications/Simulator.app"; fi
derived="${TMPDIR:-/tmp}/HikingCastStudy"
installed=$(xcrun simctl get_app_container "$device" cn.zhaodk.DreamHua app 2>/dev/null || true)
if [[ "${1:-}" == "--build" || -z "$installed" || ! -f "$installed/UpCast.meshdata" || UpCast.meshdata -nt "$installed/UpCast.meshdata" ]]; then
    xcodebuild build -project ../../../HikingApp/HikingApp.xcodeproj -scheme ChatPhotoUI -jobs 3 -configuration Debug -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO
    xcrun simctl install "$device" "$derived/Build/Products/Debug-iphonesimulator/HikingApp.app"
    if [[ "${1:-}" == "--build" ]]; then shift; fi
fi
mode=()
case "${1:-trial}" in
    trial) exec xcrun simctl launch --terminate-running-process "$device" cn.zhaodk.DreamHua -plaza-test -wardrobe ;;
    Carl|Russell|Kevin|Dug) mode=(-solo "$1") ;;
    team) mode=(-team) ;;
    plaza) mode=() ;;
    *) echo "可用参数 trial team plaza Carl Russell Kevin Dug"; exit 1 ;;
esac
xcrun simctl launch --terminate-running-process "$device" cn.zhaodk.DreamHua -plaza-test -cast-study -few "${mode[@]}" -plaza.environment 杉林溪谷
