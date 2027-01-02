#!/bin/bash
# Run after starting ./tools/local-server.sh in a second terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
for suite in local explore browse amap live-map social social-navigation track member composer storage; do
  node "tools/check-${suite}.mjs" --local
done
node tools/check-renderer.mjs
python3 tools/check-three.py
(
  cd ../HikingServer
  .venv/bin/python manage.py test common.test_mobile_patch accounts.tests_avatar accounts.tests_trail_login \
    hiking_routes.test_simulator push_mobile.tests --settings=hiking_server.settings.testing --noinput
)
./tools/build-open.sh >build/compile.log 2>&1 || { tail -60 build/compile.log; exit 1; }
tail -1 build/compile.log
python3 tools/check-hap.py OpenHarmony
node tools/capture.mjs
python3 tools/parity.py
python3 tools/check-frames.py
if [[ "${HIKING_KEEP_STAGING:-0}" != 1 ]]; then
  ./tools/clean-preview.sh
fi
