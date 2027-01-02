#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
py=../../../../.local/animation-env/bin/python
if [[ ! -x "$py" ]];then
 python3 -I -m venv ../../../../.local/animation-env
 "$py" -I -m pip install -r ../../requirements.txt
fi
mkdir -p output
"$py" -E -s sound.py
for l in zh en;do
 "$py" -E -s film.py "$l" test
 "$py" -E -s film.py "$l"
 f="output/OnTrail-V10-$l.mp4"
 ffmpeg -v error -xerror -i "$f" -f null -
 ffprobe -v error -show_entries stream=duration,nb_frames,width,height,codec_name,sample_rate,channels -of compact "$f"
done
"$py" -E -s check.py
