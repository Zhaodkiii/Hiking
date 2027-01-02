#!/bin/bash
# Only the two generated, non-interactive staging copies. Keep test evidence.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -d build && ! -L build ]] || exit 0
for stage in build/qa build/openharmony; do
  if [[ -d "$stage" && ! -L "$stage" && -f "$stage/build-profile.json5" && -f "$stage/entry/src/main/module.json5" ]]; then
    du -sh "$stage"
    rm -rf -- "$stage"
  fi
done
