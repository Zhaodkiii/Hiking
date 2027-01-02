#!/bin/bash
# Build an OpenHarmony test HAP from the HarmonyOS sources, without changing the DevEco project.
set -euo pipefail
cd "$(dirname "$0")/.."
tools="${HIKING_TOOLS:-$HOME/Library/Huawei/HikingTools}"
export OHOS_SDK_HOME="${OHOS_SDK_HOME:-$HOME/Library/Huawei/OpenHarmony}"
export OHOS_BASE_SDK_HOME="$OHOS_SDK_HOME"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
export PATH="$tools/node-v20.19.5-darwin-arm64/bin:$JAVA_HOME/bin:$OHOS_SDK_HOME/20/toolchains:$PATH"
export NODE_PATH="$tools/node_modules"
out="$PWD/build/openharmony"
mkdir -p "$out/entry"
rsync -a --delete --exclude=hiking-map-local.json --exclude=build --exclude=.cxx --exclude=.hvigor --exclude=oh_modules AppScope entry hvigor "$out/"
cp hvigorfile.ts oh-package.json5 "$out/"
sed -e 's/"HarmonyOS"/"OpenHarmony"/; s/"targetSdkVersion":/"compileSdkVersion":20,"targetSdkVersion":/' -e 's/"6.0.0(20)"/20/g' -e 's/"5.0.3(15)"/15/' build-profile.json5 > "$out/build-profile.json5"
cd "$out"
sed -i.bak 's/"phone", "tablet"/"default"/' entry/src/main/module.json5
# The desktop Previewer cannot load device N-API binaries. Keep thumbnails in
# this staging copy. Device builds still use the complete animated 3D model.
node <<'JS'
const fs=require('node:fs')
for(const name of ['entry/build-profile.json5','entry/oh-package.json5']){
  const json=JSON.parse(fs.readFileSync(name,'utf8'))
  if(json.buildOption) delete json.buildOption.externalNativeOptions
  if(json.dependencies) {
    delete json.dependencies['libhiker.so']
    delete json.dependencies['@amap/amap_lbs_map3d']
    delete json.dependencies['@amap/amap_lbs_common']
  }
  fs.writeFileSync(name,JSON.stringify(json,null,2))
}
JS
cat >entry/src/main/ets/profile/HikerBridge.ets <<'EOF'
export class HikerMesh {}
export function releaseMesh(_mesh:HikerMesh):void {}
export function loadMesh(_bytes:Uint8Array):HikerMesh { throw new Error('本地预览使用缩略图') }
export async function renderFrame(_mesh:HikerMesh, _pose:Float32Array, _w:number, _h:number):Promise<ArrayBuffer> {
  throw new Error('本地预览使用缩略图')
}
EOF
# Previewer runs desktop ArkUI without the phone's GLES map engine. Keep the
# native tile layer and exclude all commercial map bytecode from this copy.
rm -f entry/oh-package-lock.json5
cat >entry/src/main/ets/explore/AMapLayer.ets <<'EOF'
import { Frame, Pin, Stroke } from './Models'
import { DisplayPoint } from './ProviderGeometry'
@Component
export struct AMapLayer {
  @Prop pins:Pin[] = []
  @Prop strokes:Stroke[] = []
  @Prop firstActive:number = -2
  select:(id:string)=>void = () => {}
  shift:(pin:Pin)=>number = () => 0
  @Prop frame:Frame = new Frame()
  @Prop satellite:boolean = false
  @Prop hybrid:boolean = false
  @Prop rotatable:boolean = false
  @Prop interactive:boolean = true
  @Prop creditInset:number = 15
  @Prop widthVp:number = 0
  projected:(frame:Frame,convert:DisplayPoint,angle:number)=>void = () => {}
  moved:(frame:Frame)=>void = () => {}
  aboutToAppear():void { AppStorage.setOrCreate('hiking.map.provider','native') }
  build(){ Text('预览器仅支持原生底图') }
}
EOF
# Previewer has no system share service, so use the app's explicit fallback dialog.
cat >entry/src/main/ets/explore/RouteShare.ets <<'EOF'
import { common } from '@kit.AbilityKit'
export async function showRouteShare(_ctx:common.UIAbilityContext,_title:string,_text:string):Promise<void>{
  throw new Error('当前设备不支持系统分享')
}
EOF
# Huawei Core Speech Kit is absent in OpenHarmony. The preview copy must
# neither request microphone access nor substitute cloud speech recognition.
sed -i.bak '/ohos.permission.MICROPHONE/d' entry/src/main/module.json5
if [[ -f entry/src/main/ets/social/SpeechBridge.ets ]]; then
  cat >entry/src/main/ets/social/SpeechBridge.ets <<'EOF'
import { Recognizer } from './SpeechTypes'
export function supportsSpeech():boolean { return false }
export async function createRecognizer():Promise<Recognizer> {
  throw new Error('当前设备没有本机语音识别能力')
}
EOF
fi
node "$NODE_PATH/@ohos/hvigor/bin/hvigor.js" --no-daemon --mode module -p product=default -p module=entry@default assembleHap
