set -eu
mkdir -p final
l=$1
python3 store.py "$l"
for f in promo store; do
 out="final/OnTrail-V6-$f-$l"
 ffmpeg -loglevel error -y -i "$f-$l.mp4" -i "$f.wav" -map 0:v -map 1:a -t 30 -c:v copy -c:a aac -b:a 256k -ar 48000 -ac 2 -movflags +faststart "$out.mp4"
 ffmpeg -v error -xerror -i "$out.mp4" -f null -
 ffprobe -v error -show_entries stream=codec_name,channels,sample_rate,bit_rate,r_frame_rate,duration,nb_frames,width,height -of compact "$out.mp4"
 if [ "$f" = promo ];then shots='32 61 149 225 308 389 512 599 785 868';else shots='48 150 229 341 431 521 638 746 787 877';fi
 expr=$(echo "$shots"|awk '{for(i=1;i<=NF;i++){if(i>1)printf "+";printf "eq(n,%s)",$i}}')
 ffmpeg -v error -i "$out.mp4" -vf "select='$expr',scale=205:444,tile=5x2:padding=5:color=0xfaf8f1" -frames:v 1 -q:v 2 -y "$out.jpg"
done
