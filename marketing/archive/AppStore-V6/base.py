from PIL import Image as I,ImageDraw as D,ImageFont as F,ImageOps
import numpy as np,cv2,math,sys,os,subprocess as sp,json,functools
cv2.setNumThreads(2)
lang=sys.argv[1];en=lang=='en'
def tr(a,b):return b if en else a
W,H=886,1920
cache=functools.lru_cache(None)
root='../../animation/assets/'+lang+'/'
m=cv2.cvtColor(cv2.imread(root+'route.png'),cv2.COLOR_BGR2RGB)
def get(f):return I.open(f).convert('RGB')
logo=get('../../animation/assets/brand.png').resize((62,62))
comm=get(root+'comments.png')
album=get('../../animation/assets/album.png')
photos=[album.crop(b) for b in [(125,845,315,1090),(430,435,766,755),(820,440,1140,755)]]
photos[0]=album.crop((35,845,362,1160))
xy=np.array([(482,574),(504,560),(506,545),(512,540),(512,523),(525,518),(531,512),(545,510),(541,488),(533,481),(526,473),(529,440),(517,408),(506,405),(496,395),(484,395),(472,402),(466,415),(454,426),(431,426),(417,414),(412,395),(406,387),(430,378),(442,368),(448,353),(448,338),(459,321),(450,313),(441,299),(431,284),(446,290),(449,281),(465,278),(466,256),(477,241),(487,235),(481,225),(492,213),(486,192),(492,181),(471,151),(467,125),(460,96),(455,91),(429,93),(422,88),(426,72),(415,76),(406,72),(395,80),(379,81),(355,70),(331,69),(278,62),(272,57),(259,68),(234,65),(221,54),(195,47),(186,33),(155,38),(138,32),(116,45),(101,60),(88,51)],float)
xy[:,1]+=400
length=np.r_[0,np.cumsum(np.linalg.norm(np.diff(xy,axis=0),axis=1))];length/=length[-1]
def pt(u):return np.array([np.interp(u,length,r) for r in xy.T])
def clamp(v):return min(1,max(v,0))
def smooth(v):v=clamp(v);return v*v*(3-2*v)
def ramp(t,a,b):return smooth((t-a)/(b-a))
def pop(v):v=clamp(v)-1;return 1+2.5*v**3+1.5*v*v
def win(t,a,b,d=.35):return ramp(t,a,a+d)*(1-ramp(t,b-d,b))
def mix(a,b,v):return a+(b-a)*v
green='#093b30';cream='#fffbed';lime='#deff73';orange='#ff662a'
@cache
def font(size,cjk):
 return F.truetype('/System/Library/Fonts/'+('Hiragino Sans GB.ttc' if cjk else 'Supplemental/Arial Bold.ttf'),size,index=0)
def txt(im,x,y,s,size,color=cream,anchor='mm',weight=0):
 f=font(size,not s.isascii());D.Draw(im).text((int(x),int(y)),s,font=f,anchor=anchor,fill=color,stroke_width=weight,stroke_fill=color)
def rounded(im,b,r,c):D.Draw(im).rounded_rectangle(tuple(map(int,b)),int(r),fill=c)
@cache
def mask(w,h,r):
 a=I.new('L',(w,h));rounded(a,(0,0,w-1,h-1),r,255);return a
def tile(im,src,x,y,w,h,r):
 w,h=int(w),int(h)
 if w>1 and h>1:im.paste(ImageOps.fit(src,(w,h)),(int(x),int(y)),mask(w,h,int(r)))
white='#fdfaf1';ink='#073e33';mint='#d5f4df'
def encoder(file):
 return sp.Popen(('ffmpeg -v error -y -f rawvideo -pix_fmt rgb24 -s 886x1920 -r 30 -i - -an -c:v libx264 -preset veryfast -threads 4 -pix_fmt yuv420p -profile:v high -b:v 10800k -maxrate 10800k -minrate 10800k -bufsize 21600k -x264-params nal-hrd=cbr:force-cfr=1 -movflags +faststart '+file+'.mp4').split(),stdin=sp.PIPE)
def pipe(path,start,sec):
 return sp.Popen(f'ffmpeg -v error -threads 2 -ss {start} -i {path} -vf setpts=PTS-STARTPTS,fps=30,scale=886:1920,tpad=stop_mode=clone:stop_duration=3 -frames:v {int(sec*30)} -pix_fmt rgb24 -f rawvideo -'.split(),stdout=sp.PIPE)
def frame(p):return I.frombytes('RGB',(W,H),p.stdout.read(W*H*3))
def cap(im,s,y=183,fs=48):
 w=font(fs,not s.isascii()).getlength(s)+76
 rounded(im,(443-w/2,y-51,443+w/2,y+51),50,ink);txt(im,443,y,s,fs,white,weight=1)
def zoom(a,k,cx=.5,cy=.5):
 w,h=a.size;u=max(0,w*(1-1/k));v=max(0,h*(1-1/k))
 return a.resize((W,H),I.Resampling.BILINEAR,box=(u*cx,v*cy,w-u*(1-cx),h-v*(1-cy)))
