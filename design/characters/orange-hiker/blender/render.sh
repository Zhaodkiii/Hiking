#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [[ " $* " == *" film "* ]];then
 export FRAME_DIR="$(mktemp -d)"
 echo "Sequence in $FRAME_DIR"
fi
"$HOME/Applications/Blender 4.5 LTS.app/Contents/MacOS/Blender" -b Orange.blend -t 7 --python-exit-code 1 -P src/render.py -- "$@"
if [[ " $* " == *" film "* ]];then
 ffmpeg -loglevel error -y -framerate 12 -i "$FRAME_DIR/%04d.png" -filter_complex 'color=c=0xF5F3EB:s=576x720:r=12:d=18[bg];[bg][0:v]overlay=shortest=1:format=auto,format=yuv420p' -c:v libx264 -crf 16 -movflags +faststart -an 'renders/动作预览.mp4'
fi
