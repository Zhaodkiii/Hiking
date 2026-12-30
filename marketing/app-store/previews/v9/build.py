"""Run with .local/animation-env/bin/python marketing/app-store/previews/v9/build.py"""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
ASSETS = ROOT / 'marketing/animation/assets'
CAP = ROOT / 'captures/ios/generated/1.6.3/20261229-1736-fullscreen'
OUT = HERE / 'output'
OUT.mkdir(exist_ok=True)

def build(lang, tmp):
    cn = lang == 'zh'
    share, live = [ASSETS/lang/(name+'.mov') for name in ('share','live')]
    # Jump past incomplete tiles during the change of map scale.
    clips = ([(share,1.7,3),(share,7,5),(live,3,8),
              (CAP/'replay.mp4',0,4),(CAP/'photo.mp4',0,4),(CAP/'replay.mp4',5.4,6)]
             if cn else [(share,.7,4),(share,7,6),(live,.2,20)])
    titles = ([(.1,2.9,1270,'轻点头像，查看共享行程'),
               (3.4,7.6,1070,'对方开启共享后可见'),
               (8.4,12,1270,'登录后，发弹幕聊聊路况'),
               (16.4,19.6,420,'回看走过的路和拍过的风景')]
              if cn else [(.2,3.8,1270,'Tap a hiker to see their progress'),
                          (4.6,9.5,1070,'Only visible when shared'),
                          (10.6,15,1270,'Sign in to post live trail updates'),
                          (22,26,1270,'Track your distance as you hike')])
    args = ['ffmpeg','-hide_banner','-loglevel','error','-y']
    filters = []
    for i,(file,start,duration) in enumerate(clips):
        args += ['-ss',str(start),'-t',str(duration+.15),'-i',str(file)]
        filters.append(f'[{i}:v]fps=30,trim=end_frame={duration*30},setpts=N/(30*TB),scale=886:1920:flags=lanczos,setsar=1,format=yuv420p[c{i}]')
    n = len(clips)
    filters.append(''.join(f'[c{i}]' for i in range(n))+f'concat=n={n}:v=1:a=0[v0]')
    font = ImageFont.truetype('/System/Library/Fonts/'+('Hiragino Sans GB.ttc' if cn else 'HelveticaNeue.ttc'),54 if cn else 44,index=1)
    for j,(a,b,y,txt) in enumerate(titles):
        img = Image.new('RGBA',(886,100))
        draw = ImageDraw.Draw(img)
        assert draw.textlength(txt,font=font)<830
        draw.text((443,50),txt,font=font,anchor='mm',fill='#063c30',stroke_width=4,stroke_fill='#ffffffed')
        path = tmp/f'{j}.png'
        img.save(path)
        args += ['-loop','1','-framerate','30','-t','30','-i',str(path)]
        filters += [f'[{n+j}:v]format=rgba,fade=in:st={a}:d=0.2:alpha=1,fade=out:st={b-.2}:d=0.2:alpha=1[t{j}]',
                    f'[v{j}][t{j}]overlay=0:{y}:shortest=1[v{j+1}]']
    args += ['-i',str(ASSETS/'audio/air.wav')]
    dest = OUT/('OnTrail-V9-'+('zh-Hans' if cn else 'en-US')+'.mp4')
    run(args+['-filter_complex',';'.join(filters),'-map',f'[v{len(titles)}]','-map',f'{n+len(titles)}:a',
        '-af','volume=14dB,afade=in:d=0.35,afade=out:st=29:d=1','-c:a','aac','-ar','48000','-ac','2','-b:a','256k',
        '-c:v','libx264','-preset','veryfast','-pix_fmt','yuv420p','-profile:v','high','-level:v','4.0',
        '-b:v','10500k','-minrate','10500k','-maxrate','10500k','-bufsize','21M','-x264-params','nal-hrd=cbr:force-cfr=1',
        '-r','30','-t','30','-movflags','+faststart',str(dest)], check=True)
    run(['ffmpeg','-v','error','-xerror','-i',str(dest),'-f','null','-'],check=True)
    run(['ffprobe','-v','error','-show_entries','stream=codec_name,width,height,avg_frame_rate,duration,nb_frames,channels,sample_rate,bit_rate','-of','compact',str(dest)],check=True)

if __name__ == '__main__':
    with TemporaryDirectory() as d:
        for locale in ('zh','en'):
            build(locale,Path(d))
