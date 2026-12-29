#!/bin/bash
set -eu
cd "$(dirname "$0")/output"
ffmpeg -loglevel error -y -i B.mp4 -i B2.mp4 -filter_complex '[0:v][1:v]hstack=inputs=2[v]' -map '[v]' -map 1:a -c:a copy -c:v libx264 -preset fast -crf 16 -movflags +faststart comparison.mp4
ffmpeg -loglevel error -xerror -i comparison.mp4 -f null -
