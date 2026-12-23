#!/bin/bash
# Run on a dedicated, already booted simulator. No account or production server required.
set -euo pipefail
umask 077
device="${1:?Pass the UDID of a booted iOS simulator}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/hk18k.XXXXXXXX")"
derived="${HK18K_DERIVED_DATA:-$work/build}"
bundle=cn.zhaodk.DreamHua
server=""
cleanup() {
    if [[ -n "$server" ]]; then
        kill -TERM "$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    local app
    app="$(xcrun simctl get_app_container "$device" "$bundle" data 2>/dev/null || true)"
    if [[ -n "$app" && -f "$app/Documents/HK27/.hk18k" ]] && cmp -s "$work/owner" "$app/Documents/HK27/.hk18k"; then
        rm -rf "$app/Documents/HK27"
    fi
    rm -rf "$work"
}
trap cleanup EXIT
cd "$root/HikingApp"
build=(xcodebuild -project HikingApp.xcodeproj -scheme HikingApp -destination "platform=iOS Simulator,id=$device"
       -derivedDataPath "$derived" -parallel-testing-enabled NO CODE_SIGN_IDENTITY=-)
if [[ "${HK18L_ALREADY_BUILT:-0}" != 1 ]]; then "${build[@]}" build-for-testing; fi
xcrun simctl install "$device" "$derived/Build/Products/Debug-iphonesimulator/HikingApp.app"
app="$(xcrun simctl get_app_container "$device" "$bundle" data)"
[[ -n "$app" && -d "$app/Documents" ]]
uuidgen > "$work/owner"
mkdir "$app/Documents/HK27"
cp "$work/owner" "$app/Documents/HK27/.hk18k"
HK18L_ATTACHMENT_FIXTURE=1 HK18K_ARCHIVE_FIXTURE=1 "$root/HikingServer/.venv/bin/python" "$root/HikingServer/scripts/run_trail_local.py" >"$work/server.log" 2>&1 &
server=$!
for ((n=0; n<120; n++)); do
    kill -0 "$server" || { echo "Simulator fixture failed to start." >&2; exit 1; }
    if grep -q 'Uvicorn running on http://127.0.0.1:18947' "$work/server.log"; then break; fi
    sleep 0.5
done
grep -q 'Uvicorn running on http://127.0.0.1:18947' "$work/server.log"
fixture="$(dirname "$(sed -n 's/^HK-27 info: //p' "$work/server.log" | head -1)")"
cp "$fixture"/{info,token,peer-token,nearby-token,archive-token,empty-token} "$app/Documents/HK27/"
tests=()
for suite in ChatLocalIntegrationTests ChatContractTests ChatTimelineImageTests ChatUploadOverlayTests ChatStoreTests ChatAlbumTests ChatCameraTests ChatTileCaptureTests ChatAttachmentResourceTests ChatAttachmentMapTests ChatMapTests ChatPresentationTests \
             TrailTeamSessionTests RecordingChannelTests LiveCommentFeedTests CommentHitTests OutingCalendarTests; do
    tests+=("-only-testing:HikingAppTests/$suite")
done
out="$(mktemp -d "${TMPDIR:-/tmp}/hk18k-results.XXXXXXXX")"
echo "Evidence in $out"
"${build[@]}" test-without-building "${tests[@]}" -resultBundlePath "$out/HK18K.xcresult"
app="$(xcrun simctl get_app_container "$device" "$bundle" data)"
for screen in inbox waiting direct history team team-details place-details profile contacts privacy storage archived-inbox archived-room empty-inbox; do
    cp "$app/Documents/HK27/$screen.png" "$out/"
done
for screen in attach-gallery attach-place attach-area attach-routes attach-plans attach-team attach-return team-chat place-chat album-half album-full album-picked album-dark album-preview; do
    if [[ -f "$app/Documents/HK27/$screen.png" ]]; then cp "$app/Documents/HK27/$screen.png" "$out/"; fi
done
