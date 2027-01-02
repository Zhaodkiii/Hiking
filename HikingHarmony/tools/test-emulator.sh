#!/bin/bash
# Run only on our named emulator. Preserve installations and saved data.
set -euo pipefail
cd "$(dirname "$0")/.."
source tools/deveco-env.sh
name=Hiking_API20
log="$HOME/.Huawei/Emulator/deployed/$name/Log/qemu.log"
target="${HIKING_HDC_TARGET:?Specify the Hiking emulator serial first}"
check_target() {
  local port
  port=$(awk '/listen bridge socket port/{p=$NF} END{print p}' "$log")
  [[ "$port" =~ ^[0-9]+$ && "$target" == "127.0.0.1:$port" ]] &&
    hdc list targets -v | awk -v t="$target" '$1 == t && $3 == "Connected" {found=1} END{exit !found}' &&
    pgrep -f "Emulator -start $name( |$)" >/dev/null
}
check_target || { echo "No active $name on the specified port" >&2; exit 1; }
python3 tools/check-device.py
check_target || { echo "Emulator changed during tests, skipping shutdown" >&2; exit 1; }
"$HIKING_EMULATOR" -stop "$name"
for i in {1..30}; do
  if ! pgrep -f "Emulator -start $name( |$)" >/dev/null; then
    echo "Stopped $name"
    exit 0
  fi
  sleep 1
done
echo "Still waiting for $name to exit" >&2
exit 1
