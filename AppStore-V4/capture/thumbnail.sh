set -e
src=$(cat /tmp/v4src)
cd "$src/HikingApp"
p=HikingAppClient/Features/HikingRoutes/Presentation/HikingRoutePublicContent.swift
sed -i '' '/private func load() async {/a\
        if api.baseURL.host == "studio.example.invalid" { image=UIImage(named:"ridge.jpg");loadedThumbnail=identity;return }
' "$p"
xcodebuild -project HikingApp.xcodeproj -scheme HikingApp -derivedDataPath /tmp/OnTrailV4build -configuration Debug -destination 'platform=iOS Simulator,id=4EDE82D6-7A6C-446B-A487-F072FB3EB983' -jobs 6 CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO build
