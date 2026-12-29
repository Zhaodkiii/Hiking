set -eu
for l in zh en;do
(
cd "$l"
ffmpeg -v error -y -threads 3 -i raw/live.mov -i bg1.png -i bg2.png -i bg3.png -filter_complex "
[0:v]fps=30,trim=start=0.6:duration=18,setpts=PTS-STARTPTS,split=3[all][chat][loc];
[all]scale=752:1634:flags=lanczos[phone];
[chat]crop=826:544:14:642,scale=826:544,drawbox=0:0:iw:ih:white:5[chat1];
[loc]crop=880:708:116:1280,scale=822:662,drawbox=0:0:iw:ih:white:5[loc1];
[1:v]loop=loop=539:size=1:start=0,settb=1/30,setpts=N,setsar=1[b1];
[b1][2:v]overlay=y='-1920+1920*clip((t-3.4)/0.3,0,1)':enable='gte(t,3.4)'[b2];
[b2][3:v]overlay=y='-1920+1920*clip((t-11.5)/0.3,0,1)':enable='gte(t,11.5)'[bg];
[bg][phone]overlay=67:250:shortest=1[one];
[one][chat1]overlay=x='30-880*(1-clip((t-3.75)/0.35,0,1))+880*clip((t-10.9)/0.4,0,1)':y=612:enable='between(t,3.75,11.3)'[two];
[two][loc1]overlay=x='32+880*(1-clip((t-12.2)/0.4,0,1))':y=1028:enable='gte(t,12.2)',format=yuv420p[out]" -map '[out]' -r 30 -t 18 -an -c:v libx264 -threads 4 -preset veryfast -b:v 10500k -minrate 10500k -maxrate 10500k -bufsize 20M -x264-params nal-hrd=cbr:force-cfr=1 -movflags +faststart final/00-OnTrail.mp4
ffmpeg -v error -y -ss 4.8 -i final/00-OnTrail.mp4 -frames:v 1 poster.png
ffmpeg -v error -y -i final/00-OnTrail.mp4 -vf 'fps=1/3,scale=160:-1,tile=6x1:padding=2' -frames:v 1 /tmp/3film-$l.jpg
ffprobe -v error -show_entries stream=duration,width,height,nb_frames,r_frame_rate final/00-OnTrail.mp4
)
done
