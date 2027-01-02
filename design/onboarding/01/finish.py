import numpy as np,subprocess
from scipy.signal import butter,sosfilt
from scipy.io.wavfile import write
from PIL import Image,ImageDraw,ImageFont,ImageFilter
sr=44100;t=np.arange(sr*10)/sr
rng=np.random.default_rng(38)
def air(lo,hi):
 a=sosfilt(butter(3,[lo,hi],fs=sr,btype='bandpass',output='sos'),rng.normal(size=t.size))
 return a/a.std()
a=air(75,240)*.018+air(340,1700)*(.003+.007*np.clip((t-6)/4,0,1))
for start in (7.87,8.12,8.84):
 u=t-start
 a+=.024*np.exp(-((u-.078)/.044)**2)*np.sin(6.283*(2450*u+5600*u*u-37500*u**3))
a*=np.clip(np.minimum(t,10-t)*2,0,1)
write('air.wav',sr,(a*32000).astype('int16'))
w,h=540,960
font=ImageFont.truetype('/System/Library/Fonts/STHeiti Medium.ttc',27)
proc=subprocess.Popen('ffmpeg -loglevel error -y -f rawvideo -s 540x960 -pix_fmt rgb24 -r 15 -i - -i air.wav -c:v libx264 -crf 16 -pix_fmt yuv420p -movflags +faststart -c:a aac -b:a 128k 第一幕-想出去走走.mp4'.split(),stdin=subprocess.PIPE)
for i in range(150):
 im=Image.open('frames/%03d.png'%(i+1)).convert('RGB');t=i/15
 gl=im.filter(ImageFilter.GaussianBlur(10))
 arr=np.array(im,dtype=float);arr+=np.maximum(np.array(gl,dtype=float)-140,0)*.18
 Y,X=np.ogrid[-1:1:h*1j,-1:1:w*1j]
 arr*=(1-.085*(X*X+Y*Y)-.31*np.exp(-((Y-.73)/.28)**2))[:,:,None]
 im=Image.fromarray(np.clip(arr*min(1,(i+1)/7),0,255).astype('uint8'))
 for start,end,line in [(0.4,3.12,'又是熟悉的一天。'),(3.22,6.41,'有多久，没去看看远方了？'),(6.6,8.1,'山的那边……'),(8.23,10.25,'去看看吧。')]:
  fade=min(1,(t-start)*4,(end-t)*4)
  if fade>0:
   layer=im.copy();draw=ImageDraw.Draw(layer);draw.text((270,822),line,font=font,anchor='mm',fill='#fff9ec',stroke_width=1,stroke_fill='#382e38')
   im=Image.blend(im,layer,fade)
 proc.stdin.write(im.tobytes())
proc.stdin.close();assert proc.wait()==0
