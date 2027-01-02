cd "$(dirname "$0")"
"$HOME/Applications/Blender 4.5 LTS.app/Contents/MacOS/Blender" -b ../../characters/orange-hiker/blender/Orange.blend --python-exit-code 1 -P film.py -- "$@" >log 2>&1
