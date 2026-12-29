set -eu
cd "$1"

ffmpeg -v error -y -threads 3 -i raw/share.mov -i raw/share.mov -i bg1.png -i bg2.png -i bg3.png -i raw/comments.png -i raw/members.png -filter_complex "
[2:v]loop=loop=539:size=1:start=0,settb=1/30,setpts=N,setsar=1[b1];
[b1][3:v]overlay=enable='gte(t,3.4)'[b2];
[b2][4:v]overlay=enable='gte(t,12.5)'[bg];
[0:v]fps=30,trim=start=1.3:duration=12.6,setpts=PTS-STARTPTS,scale=724:1574:flags=lanczos,setsar=1[f];
[bg][f]overlay=81:256:enable='lt(t,12.5)'[one];
[1:v]fps=30,trim=start=1.3:duration=12.6,setpts=PTS-STARTPTS,crop=1140:608:32:1888,scale=820:438:flags=lanczos[card];
[one][card]overlay=x=33:y='1389+590*pow(1-clip((t-6.2)/0.5,0,1),3)':enable='between(t,6.2,12.49)'[three];
[6:v]split=2[ma][mb];[ma]crop=1206:1050:0:129,scale=724:630:flags=lanczos[base];
[mb]crop=1050:990:78:1178,scale=810:764:flags=lanczos[data];
[three][base]overlay=x=81:y='300+1650*pow(1-clip((t-12.5)/0.5,0,1),3)':enable='gte(t,12.5)'[four];
[four][data]overlay=x=38:y='925+1020*pow(1-clip((t-13)/0.6,0,1),3)':enable='gte(t,13)',format=yuv420p[out]" -map '[out]' -r 30 -t 18 -an -c:v libx264 -threads 4 -preset veryfast -b:v 10500k -minrate 10500k -maxrate 10500k -bufsize 20M -x264-params nal-hrd=cbr:force-cfr=1 -movflags +faststart final/00-OnTrail.mp4
ffmpeg -v error -y -ss 8 -i final/00-OnTrail.mp4 -frames:v 1 poster.png
ffmpeg -v error -y -i final/00-OnTrail.mp4 -vf 'fps=1/3,scale=168:-1,tile=6x1:padding=2' -frames:v 1 /tmp/4film-$1.jpg
ffprobe -v error -show_entries stream=duration,width,height,nb_frames,r_frame_rate final/00-OnTrail.mp4
