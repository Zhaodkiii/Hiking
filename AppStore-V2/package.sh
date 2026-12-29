set -eu
for l in zh en;do
  f="$l/final/00-OnTrail.mp4"
  ffmpeg -loglevel error -y -ss 7.80 -i "$l/Focus.mp4" -frames:v 1 "$l/focus.png"
  ffprobe -v error -select_streams v:0 -show_entries stream=width,height,codec_name,r_frame_rate,duration,bit_rate,nb_frames "$l/Focus.mp4"
  ffmpeg -loglevel error -y -ss 3.75 -i "$f" -frames:v 1 "$l/poster.png"
  ffmpeg -loglevel error -y -i "$l/final/0%d.png" -vf 'scale=396:-1,tile=6x1:padding=12:margin=12:color=0xecefe9' -frames:v 1 "$l/overview.png"
  ffmpeg -loglevel error -y -threads 3 -i "$f" -vf 'fps=1/2,scale=145:-2,tile=6x2:padding=2:color=0xdddddd' -frames:v 1 "/tmp/qc-$l.jpg"
  ffprobe -v error -select_streams v:0 -show_entries stream=width,height,codec_name,r_frame_rate,duration,bit_rate,nb_frames "$f"
  if [ "$l" = zh ];then suffix=zh-Hans;else suffix=en-US;fi
  (cd "$l"; zip -q -0 "../OnTrail-V2-$suffix.zip" final/00-OnTrail.mp4 final/0*.png poster.png overview.png count.png Focus.mp4 focus.png README.txt)
  unzip -t "OnTrail-V2-$suffix.zip" | tail -1
done
