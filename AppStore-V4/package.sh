set -eu
for l in zh en;do
 if [ "$l" = zh ];then tag=zh-Hans;else tag=en-US;fi
 (cd "$l"
 ffmpeg -v error -y -i final/0%d.png -vf 'scale=424:-1,tile=4x2:padding=10:margin=10:color=0xd8d9d0' -frames:v 1 overview.png
 zip -q -0 "../OnTrail-V4-$tag.zip" final/* poster.png overview.png raw/{detail,comments,roster,members,place,photo,profile}.png raw/share.mov README.txt
 unzip -t "../OnTrail-V4-$tag.zip"|tail -1)
done
