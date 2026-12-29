set -e
python3 film.py "$1"
f=OnTrail-V5-$1.mp4
ffmpeg -v error -xerror -i "$f" -f null -
ffmpeg -v error -i "$f" -vf "select='eq(n,17)+eq(n,56)+eq(n,113)+eq(n,166)+eq(n,263)+eq(n,358)+eq(n,431)+eq(n,526)+eq(n,650)+eq(n,709)',scale=204:442,tile=5x2:padding=3" -q:v 2 -frames:v 1 -y Storyboard-$1.jpg
echo "$1 passed"
