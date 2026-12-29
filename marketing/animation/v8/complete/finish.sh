#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
py=../../../../.local/animation-env/bin/python
"$py" -E -s sound.py
for l in zh en;do
 "$py" -E -s film.py "$l" intro
 f="output/OnTrail-V8-$l.mp4"
 ffmpeg -v error -y -fflags +genpts -r 30 -f h264 -i "concat:output/intro-$l.h264|output/body-$l.h264" -i output/mix.wav -vf setpts=N/30/TB -c:v libx264 -preset veryfast -threads 5 -pix_fmt yuv420p -b:v 10500k -maxrate 10500k -minrate 10500k -bufsize 21M -x264-params nal-hrd=cbr:force-cfr=1 -c:a aac -ar 48000 -ac 2 -b:a 256k -movflags +faststart "$f"
 ffmpeg -v error -xerror -i "$f" -f null -
 ffmpeg -loglevel error -i "$f" -vf "select='eq(n,14)+eq(n,41)+eq(n,70)+eq(n,114)+eq(n,182)+eq(n,282)+eq(n,415)+eq(n,538)+eq(n,693)+eq(n,745)+eq(n,783)+eq(n,882)',scale=208:450,tile=4x3:padding=3" -frames:v 1 -q:v 2 -y "output/story-$l.jpg"
done
"$py" -E -s check.py
