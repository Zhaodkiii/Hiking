#!/bin/bash
# Project-local build dependencies for Apple Silicon. Never writes shell startup files.
set -euo pipefail
if [[ "$(uname -sm)" != "Darwin arm64" ]]; then
  echo "This bootstrap is for Apple Silicon macOS." >&2
  exit 1
fi
sdk="${OHOS_SDK_HOME:-$HOME/Library/Huawei/OpenHarmony}"
tools="${HIKING_TOOLS:-$HOME/Library/Huawei/HikingTools}"
jdk="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
test -x "$jdk/bin/java" || { echo "Set JAVA_HOME to a JDK 21 installation." >&2; exit 1; }
mkdir -p "$sdk" "$tools"
tmp=$(mktemp -d -t hiking-tools)
trap 'rm -rf -- "$tmp"' EXIT
download() {
  curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$tmp/$1" "$2"
  (cd "$tmp" && printf '%s  %s\n' "$3" "$1" | shasum -a 256 -c -)
}
if [[ ! -e "$sdk/20" ]]; then
  download sdk.tar.gz 'https://repo.huaweicloud.com/openharmony/os/6.0-Release/L2-SDK-MAC-M1-PUBLIC.tar.gz' \
    d4b0c942cbc8dfc7f28f49c0f33648f332d43c3a51399f2463655c2ef1f2c659
  tar -xzf "$tmp/sdk.tar.gz" -C "$tmp"
  mkdir -p "$tmp/20"
  for part in "$tmp"/sdk/packages/ohos-sdk/darwin/*.zip; do
    unzip -oq "$part" -d "$tmp/20"
  done
  mv "$tmp/20" "$sdk/20"
fi
test -x "$sdk/20/toolchains/hdc" && test -x "$sdk/20/previewer/common/bin/Previewer" && test -d "$sdk/20/ets" || {
  echo "Incomplete API 20 SDK in $sdk. Set OHOS_SDK_HOME to an empty directory to install separately." >&2
  exit 1
}
node=node-v20.19.5-darwin-arm64
if [[ ! -x "$tools/$node/bin/node" ]]; then
  download node.tgz "https://nodejs.org/dist/v20.19.5/$node.tar.gz" \
    cfed7503d8d99fbcf2f52e408ec52f616058eb0867b34dbc3437259993ef5cba
  tar -xzf "$tmp/node.tgz" -C "$tools"
fi
export PATH="$tools/$node/bin:$PATH"
cd "$tools"
if ! node -e 'for (const name of ["hvigor","hvigor-ohos-plugin"]) if(require("./node_modules/@ohos/"+name+"/package.json").version!=="6.20.0") process.exit(1)' 2>/dev/null; then
  printf '%s\n' '@ohos:registry=https://repo.harmonyos.com/npm/' > "$tmp/npmrc"
  npm install --userconfig "$tmp/npmrc" --save-exact --ignore-scripts --no-audit --no-fund \
      @ohos/hvigor@6.20.0 @ohos/hvigor-ohos-plugin@6.20.0
fi
echo "OpenHarmony API 20 + hvigor 6.20.0 available"
