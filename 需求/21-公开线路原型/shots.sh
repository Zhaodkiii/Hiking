#!/bin/bash
set -e
cd "$(dirname "$0")"
for n in "$@"; do
 xcrun simctl launch --terminate-running-process booted local.hiking.publishdesign -page "$n" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN >/dev/null
 sleep 9
 xcrun simctl io booted screenshot "screens/$n.png" 2>/dev/null
 sips -Z 714 "screens/$n.png" --out "/tmp/p$n.png" >/dev/null
done
