#!/bin/bash
# Native HarmonyOS build with the official local DevEco SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
source tools/deveco-env.sh
test -x "$DEVECO_HOME/tools/hvigor/bin/hvigorw" || { echo "DevEco Studio not found in $DEVECO_HOME" >&2; exit 1; }
if [[ ! -d entry/oh_modules/@amap/amap_lbs_map3d || ! -d entry/oh_modules/libhiker.so ]]; then
  ohpm install
fi
python3 tools/local-map-config.py
trap 'rm -f entry/src/main/resources/rawfile/hiking-map-local.json' EXIT
hvigorw --no-daemon --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap
python3 tools/check-hap.py HarmonyOS
