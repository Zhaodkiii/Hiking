#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
envdir=$root/.local/animation-env
[[ -x "$envdir/bin/python" ]] || python3 -I -m venv "$envdir"
unset PYTHONPATH PYTHONHOME
export PATH="$envdir/bin:$PATH" PYTHONNOUSERSITE=1
python -I -m pip install -q --disable-pip-version-check -r marketing/animation/requirements.txt
if [[ ${1:-v7} == v7 ]]; then
 python marketing/animation/v7/film.py
 python marketing/animation/v7/review.py
 bash marketing/animation/v7/compare.sh
 for f in marketing/animation/v7/output/*.mp4;do ffmpeg -v error -xerror -i "$f" -f null -;done
 exit
fi
case $1 in V5|V6) ;; *) exit 2;; esac
lang=${2:-zh}
case $lang in zh|en) ;; *) exit 2;; esac
mkdir -p .local/jobs
job=$(mktemp -d "$root/.local/jobs/$1.XXXXXX")
dir=$job/archive/AppStore-$1
mkdir -p "$job/animation" "$dir"
ln -s "$root/marketing/animation/assets" "$job/animation/assets"
cp marketing/archive/AppStore-"$1"/*.{py,sh} "$dir/"
cd "$dir"
echo "$dir"
if [[ $1 == V5 ]];then
 python crew.py
 if [[ ${3:-} == test ]]; then python film.py "$lang" test; else bash render.sh "$lang";fi
else
 python mix.py
 if [[ ${3:-} == test ]]; then python promo.py "$lang" test; else python promo.py "$lang"; bash package.sh "$lang";fi
fi
