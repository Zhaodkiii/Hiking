#!/bin/bash
set -eu
cd "$(dirname "$0")"
url=$(python3 -c 'import pathlib;print(pathlib.Path("index.html").resolve().as_uri())')
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --no-first-run --user-data-dir="$dir" --disable-background-networking --hide-scrollbars --window-size=402,874 --force-device-scale-factor=3 --screenshot="$PWD/发布者主页.png" "$url?export&follow=1#author"
