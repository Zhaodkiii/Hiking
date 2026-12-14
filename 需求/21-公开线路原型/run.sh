#!/bin/bash
set -e
cd "$(dirname "$0")"
app=/tmp/HikeDesign.app
mkdir -p "$app" screens
cat >"$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.hiking.publishdesign</string>
<key>CFBundleName</key><string>线路原型</string>
<key>CFBundleExecutable</key><string>HikeDesign</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>
<key>UILaunchScreen</key><dict/><key>MinimumOSVersion</key><string>26.0</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
</dict></plist>
PLIST
xcrun --sdk iphonesimulator swiftc -parse-as-library -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target "$(uname -m)-apple-ios26.0-simulator" Prototype.swift -o "$app/HikeDesign"
codesign -fs - "$app"
xcrun simctl install booted "$app"
xcrun simctl launch --terminate-running-process booted local.hiking.publishdesign -page "${1:-1}" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
