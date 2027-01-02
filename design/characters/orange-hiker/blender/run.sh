#!/bin/bash
cd "$(dirname "$0")"
exec "$HOME/Applications/Blender 4.5 LTS.app/Contents/MacOS/Blender" -b --factory-startup -t 7 --python-exit-code 1 -P src/build.py -- "$@"
