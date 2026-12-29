set -eu
cd "$1"
cp "../../../animation/assets/$1/live.mov" raw/approach.mov
ffmpeg -v error -y -threads 3 -i raw/approach.mov -i raw/share.mov -i bg1.png -i bg2.png -i bg3.png -i raw/comments.png -i raw/members.png -filter_complex "
[2:v]loop=loop=539:size=1:start=0,settb=1/30,setpts=N,setsar=1[b1];
[b1][3:v]overlay=enable='gte(t,4)'[b2];
[b2][4:v]overlay=enable='gte(t,12.5)'[bg];
[0:v]fps=30,trim=duration=4,scale=724:1574:flags=lanczos,setsar=1[f];
[bg][f]overlay=81:256:enable='lt(t,4)'[one];
[5:v]crop=1206:1950:0:140,scale=740:1196:flags=lanczos,format=rgba,geq=r='if(between(hypot(X-322,Y-767),51,57),255,r(X,Y))':g='if(between(hypot(X-322,Y-767),51,57),119,g(X,Y))':b='if(between(hypot(X-322,Y-767),51,57),35,b(X,Y))':a=255[p];
[one][p]overlay=73:262:enable='between(t,4,12.49)'[two];
[1:v]fps=30,trim=start=7.4:duration=8,setpts=PTS-STARTPTS+5/TB,crop=1140:608:32:1888,scale=820:438:flags=lanczos[card];
[two][card]overlay=x=33:y='1362+590*pow(1-clip((t-5)/0.5,0,1),3)':enable='between(t,5,12.49)'[three];
[6:v]split=2[ma][mb];[ma]crop=1206:1740:0:170,scale=724:1044:flags=lanczos[base];
[mb]crop=1050:990:78:1178,scale=810:764:flags=lanczos[data];
[three][base]overlay=x=81:y='258+1650*pow(1-clip((t-12.5)/0.5,0,1),3)':enable='gte(t,12.5)'[four];
[four][data]overlay=x=38:y='1028+980*pow(1-clip((t-13)/0.6,0,1),3)':enable='gte(t,13)',format=yuv420p[out]" -map '[out]' -r 30 -t 18 -an -c:v libx264 -threads 4 -preset veryfast -b:v 10500k -minrate 10500k -maxrate 10500k -bufsize 20M -x264-params nal-hrd=cbr:force-cfr=1 -movflags +faststart final/00-OnTrail.mp4
ffmpeg -v error -y -ss 8 -i final/00-OnTrail.mp4 -frames:v 1 poster.png
ffmpeg -v error -y -i final/00-OnTrail.mp4 -vf 'fps=1/3,scale=168:-1,tile=6x1:padding=2' -frames:v 1 /tmp/4film-$1.jpg
ffprobe -v error -show_entries stream=duration,width,height,nb_frames,r_frame_rate final/00-OnTrail.mp4
