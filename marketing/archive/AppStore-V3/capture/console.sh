set -e
d=4EDE82D6-7A6C-446B-A487-F072FB3EB983
app=cn.zhaodk.hiking.localStudioV3
if [ "$1" = en ]; then args="-AppleLanguages (en) -AppleLocale en_US -english";else args="-AppleLanguages (zh-Hans) -AppleLocale zh_CN";fi
mkdir -p "../$1/raw"
root=$(xcrun simctl get_app_container "$d" "$app" data)
function shot(){ echo "$1" > "$root/Documents/shot"; }
function grab(){ xcrun simctl io "$d" screenshot "../$lang/raw/$1.png" >/dev/null 2>&1; }
lang=$1
shot live
xcrun simctl launch --console --terminate-running-process "$d" "$app" $args -plaza-test
