"""Three independent tests of movement, path tracking and camera acting."""
from stride import events,stride
import sys,subprocess,wave
from math import sin,cos,pi
from PIL import Image,ImageOps,ImageFilter,ImageDraw
import numpy as np
from actors import draw,PLAZA,size,ROOT
assets=ROOT/'marketing/animation/assets'
out=ROOT/'marketing/animation/v7/output'
out.mkdir(exist_ok=True)
def rgb(path):return Image.open(path).convert('RGB')
def view(i,c):return ImageOps.fit(rgb(PLAZA/f'Vista{i}.png'),size,centering=(c,.5))
valley=view(0,.54)
sunset=view(2,.19)
photo=rgb(PLAZA/'Vista2.png').crop((159,0,883,724))
trail=rgb(assets/'zh/route.png')
scale=trail.width/634
# Sample the ridge line directly from the original route screenshot.
pixels=np.array(trail)
pts=[]
for x in range(round(395*scale),round(138*scale),-1):
 y=round((pts[-1][1] if pts else 480)*scale)
 strip=pixels[y-9:y+10,x].astype(float)
 dark=np.maximum(0,130-strip.mean(axis=1))
 pts.append((x/scale,(y+np.average(np.arange(-9,10),weights=dark) if dark.sum() else y)/scale))
pts=np.array(pts)
pts[:,1]=np.convolve(np.pad(pts[:,1],5,mode='edge'),np.ones(11)/11,'valid')
arc=np.r_[0,np.linalg.norm(np.diff(pts,axis=0),axis=1).cumsum()]
def smooth(t):
 t=min(max(t,0),1)
 return t*t*(3-2*t)
def blink(t):return max(0,1-abs(t)*10)
def ground(bg,cast):
 shade=draw(cast,1).getchannel('A').filter(ImageFilter.GaussianBlur(8)).point(lambda a:a*.24)
 contact=Image.new('L',size)
 for _,x,y,_,u,*rest in cast:
  ImageDraw.Draw(contact).ellipse((x-.43*u,y-.045*u,x+.43*u,y+.05*u),102)
 bg=bg.copy()
 for mask in [shade,contact.filter(ImageFilter.GaussianBlur(10))]:bg.paste((38,25,13),(0,0,*size),mask)
 fg=draw(cast,0)
 bg.paste(fg,(0,0),fg)
 return bg
def course(t,follow=False):
 progress,center,unit,targets=stride(t,arc,pts)
 d=arc[-1]*(progress/10 if follow else t/5)
 x,y=[np.interp(d,arc,col) for col in pts.T]
 zoom=3.35
 cx=395-257*t/5
 cy=500-45*t/5
 if follow:
  zoom=4.8-2.14*smooth((t-1.4)/3.55)
  cx=395-257*progress/10-14*(1-smooth(t/4))
  cy=444+38*(1-smooth(t/4))
 s=scale/zoom
 bg=trail.transform(size,Image.Transform.AFFINE,(s,0,cx*scale-443*s,0,s,cy*scale-960*s),Image.Resampling.BILINEAR)
 def xy(x,y):return (443+(x-cx)*zoom,960+(y-cy)*zoom)
 path=[xy(*p) for p in pts[arc<d]]+[xy(x,y)]
 if len(path)>1:
  for w,color in [(28,'#fffdf5'),(17,'#ff622c')]:
   ImageDraw.Draw(bg).line(path,color,w,joint='curve')
 return bg,path[-1],arc[-1]*zoom/5.5
def frame(scene,t):
 if scene=='A':
  cast=[]
  for i,offset in enumerate([-1.83,-.61,.61,1.83]):
   u=512/(7.88+.32*(i in (0,3))-t)
   a=2*pi*(t/1.1+i*.29)
   cast.append((i,443+offset*u*(1+.65*(1-smooth(t/4.7))),1060+u*3,u,u,-.16*offset*(1-smooth(t/4.7))+.06*sin(i*2+t),a,1,0,blink(t-1-i*.64),.24*sin(i+t*1.5),.05,.17))
  return ground(valley,cast)
 if scene=='B2':
  bg,(x,y),u=course(t,True)
  progress,center,unit,targets=stride(t,arc,pts)
  return ground(bg,[(3,x,y,0,u,-pi/2,pi*progress,1,0,blink(t-1.56)+blink(t-3.92),.16*sin(t*2),.095+.028*sin(progress*2*pi),.075,targets)])
 if scene=='B':
  bg,(x,y),u=course(t)
  return ground(bg,[(3,x,y,0,u,-1.47,2*pi*t,1,0,blink(t-1.6)+blink(t-3.8),.18*sin(t*2),.09,.23)])
 lift=sum((b-a)*smooth((t-start)/(end-start)) for (start,a),(end,b) in zip(beats,beats[1:]))
 k=smooth((t-2.76)/.81)
 if k<1:
  bg=ground(sunset,[(1,443,1575,0,372+23*smooth(t/2),.35*(1-smooth(t/1.86)),1.7*t,0,lift,blink(t-.77)+blink(t-2.53),-.15*cos(t*3)*(1-lift),.03*sin(t*2),.07)])
 if k>0:
  final,(x,y),_=course(3.15)
  bg=Image.blend(bg,final,k) if k<1 else final
 if t>=2.53:
  q=smooth((t-3.15)/1.15)
  side=int(190+538*(1-q))
  x,y=443,960
  if q:
   x=443+(course_point[0]-443)*q;y=960+(course_point[1]-128-960)*q-180*sin(pi*q)
   ImageDraw.Draw(bg).ellipse((x-22,y+106,x+22,y+150),'#ff622c','white',7)
  square=ImageOps.expand(photo.resize((side,side)),12,'white')
  card=square.convert('RGBA').rotate(-4*(1-q),Image.Resampling.BICUBIC,expand=True)
  pos=(round(x-card.width/2),round(y-card.height/2))
  mask=Image.new('L',size);mask.paste(card.getchannel('A'),(pos[0],pos[1]+12))
  bg.paste((20,37,28),(0,0,*size),mask.filter(ImageFilter.GaussianBlur(20)).point(lambda a:a*.36))
  bg.paste(card,pos,card)
  if t<2.77:bg=Image.blend(bg,white,1-smooth((t-2.53)/.24))
 return bg
white=Image.new('RGB',size,'white')
course_point=course(3.15)[1]
beats=[(0,0),(1.16,0),(1.43,-.09),(2.04,1),(2.52,1),(2.62,.96),(2.81,1),(3.3,1),(4.03,-.04),(4.32,.02)]
def sound(scene):
 rate=48000
 def read(name):
  with wave.open(str(assets/'audio'/(name+'.wav'))) as f:
   assert (f.getframerate(),f.getnchannels(),f.getsampwidth())==(rate,2,2)
   raw=np.frombuffer(f.readframes(f.getnframes()),'<i2').reshape(-1,2).astype(float)
   return raw/np.abs(raw).max()
 mix=read('air')[:rate*5]*.13
 def add(name,at,gain):
  if at>=5:return
  data=read(name)
  peak=np.abs(data).max(axis=1).argmax()
  start=max(0,peak-3000)
  sample=data[start:peak+14500].copy()
  sample[:600]*=np.linspace(0,1,600)[:,None];sample[-2000:]*=np.linspace(1,0,2000)[:,None]
  a=round(at*rate)-peak+start
  mix[max(a,0):a+len(sample)]+=gain*sample[max(0,-a):len(mix)-a]
 if scene=='C':
  add('snap',2.53,.57);add('ping',4.3,.19)
 else:
  for j,t in enumerate(events[:-1] if scene=="B2" else np.arange(0,5,.55 if scene=='A' else .5)):
   add('step',t,(.10+.047*t if scene=='A' else .32)*(1-.18*(j%2)))
   if scene=='A':add('step',t+.23,.11)
 mix[:900]*=np.linspace(0,1,900)[:,None];mix[-8000:]*=np.linspace(1,0,8000)[:,None]
 path=out/(scene+'.wav')
 with wave.open(str(path),'wb') as f:
  f.setparams((2,2,rate,0,'NONE',''));f.writeframes((mix.clip(-1,1)*32760).astype('<i2').tobytes())
 return path
if __name__=='__main__':
 for name in sys.argv[1:] or ['A','B','C','B2']:
  cmd=['ffmpeg','-loglevel','error','-y','-f','rawvideo','-pix_fmt','rgb24','-s','886x1920','-r','30','-i','-','-i',str(sound(name)),'-c:v','libx264','-crf','15','-preset','fast','-pix_fmt','yuv420p','-c:a','aac','-b:a','192k','-movflags','+faststart',str(out/(name+'.mp4'))]
  with subprocess.Popen(cmd,stdin=subprocess.PIPE) as p:
   for j in range(150):p.stdin.write(frame(name,j/30).tobytes())
  if p.returncode:raise SystemExit(p.returncode)
