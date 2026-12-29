set -e
for cut in promo store;do
 python3 $cut.py "$1"
 test "$(ffprobe -v error -show_entries stream=nb_frames -of csv=p=0 "$cut-$1.mp4")" = 900
 echo "$cut-$1 ok"
done
