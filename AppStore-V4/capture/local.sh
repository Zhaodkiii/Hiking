set -e
d=2DCDC8C2-36A8-4F70-994D-E67084818B54
app=cn.zhaodk.hiking.localStudioV4
if [ "$1" = en ]; then args="-AppleLanguages (en) -AppleLocale en_US -english";else args="-AppleLanguages (zh-Hans) -AppleLocale zh_CN";fi
mkdir -p "../$1/raw"
root=$(xcrun simctl get_app_container "$d" "$app" data)
function shot(){ echo "$1" > "$root/Documents/shot"; }
function grab(){ xcrun simctl io "$d" screenshot "../$lang/raw/$1.png" >/dev/null 2>&1; }
lang=$1
