set -eu
for l in zh en;do
 if [ "$l" = zh ]; then suffix=zh-Hans;else suffix=en-US;fi
 (cd "$l"
 ffmpeg -loglevel error -y -i final/0%d.png -vf 'scale=396:-1,tile=6x1:padding=12:margin=12:color=0xf0f4ef' -frames:v 1 overview.png
 zip -q -0 "../OnTrail-V3-$suffix.zip" final/* poster.png overview.png raw/{end,near,wide,trail,profile}.png raw/live.mov README.txt
 unzip -t "../OnTrail-V3-$suffix.zip"|tail -1)
done
