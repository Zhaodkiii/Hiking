from land import *
from math import sin,cos,pi
from PIL import ImageFilter
background=I.fromarray(np.uint8(np.repeat(np.linspace([251,249,240],[213,239,222],H)[:,None,:],W,1)))
brand=get('../../animation/assets/brand.png')
alt=np.array(json.load(open('../../animation/assets/path.json')))[:,2]
slopes=np.r_[0,np.cumsum(np.linalg.norm(np.diff(np.array(json.load(open('../../animation/assets/path.json')))[:,0:2],axis=0),axis=1))]
slopes/=slopes[-1]
def position(t):
 for a,b,lo,hi in [(3.55,9.28,0,.349),(10.78,12.4,.349,.479),(13.39,18,.479,.714),(18,23.42,.714,1)]:
  if t<=b:return lo+(hi-lo)*ramp(t,a,b)
 return 1.
def label(im,x,y,s,n,c=ink):txt(im,x,y,s,n,c,weight=1 if n>47 else 0)
def circle(im,x,y,r,col):D.Draw(im).ellipse((x-r,y-r,x+r,y+r),fill=col)
@cache
def shade(w,h):
 a=I.new('L',(w,h));D.Draw(a).ellipse((int(.13*w),int(.17*h),int(.87*w),int(.83*h)),fill=115);return a.filter(ImageFilter.GaussianBlur(h*.19))
def person(im,i,x,y,height,yaw,beat,walk,jump=0,lift=0,air=0):
 if height<3 or x<-height or x>W+height:return
 a=render(i,yaw,beat,lift,jump,walk)
 hh=int(height*1.135);ww=int(hh*.769)
 sh=shade(max(4,int(height*.88)),max(3,int(height*.18)))
 im.paste((17,54,37),(int(x-sh.width*.46),int(y-sh.height*.5),int(x-sh.width*.46)+sh.width,int(y-sh.height*.5)+sh.height),sh)
 a=a.resize((ww,hh),I.Resampling.BILINEAR)
 im.paste(a,(int(x-ww*.5),int(y-hh*.929-air-abs(sin(beat))*height*.036*walk)),a)
def elevation(im,u,t):
 y=int(1655+420*(1-win(t,3.75,15.24,.56)))
 if y>1915:return
 rounded(im,(87,y,799,y+161),52,white)
 for x,s,n in [(240,tr('已走里程','Distance'),f'{u*13.5:.2f} km'),(622,tr('当前海拔','Elevation'),f'{np.interp(u,slopes,alt):.0f} m')]:
  label(im,x,y+46,s,29,'#508771');label(im,x,y+106,n,55)
 D.Draw(im).line((438,y+34,438,y+126),'#cee2d8',3)
def picture(im,x,y,w,k,angle):
 w=int(w)
 if w<4:return
 border=int(max(5,w*.034));ht=int(w*.76)
 a=I.new('RGBA',(w+2*border,ht+2*border))
 rounded(a,(0,0,a.width-1,a.height-1),border*1.6,white)
 tile(a,photos[k],border,border,w,ht,border)
 a=a.rotate(angle,I.Resampling.BICUBIC,expand=True)
 im.paste(a,(int(x-a.width/2),int(y-a.height/2)),a)
def bubbles(im,t):
 lines=tr(['小舟   山顶出太阳了吗？','白露   已经看到云海啦！','晓峰   我在前面的观景台等你们。'],['Eli   Is it sunny at the top?','Sam   I can see the clouds!','Ray   See you at the lookout!'])
 for j,s in enumerate(lines):
  tt=t-14.72-j*.78
  if 0<tt<3.8:
   w=font(39,not s.isascii()).getlength(s)+142
   x=int(mix(917,[95,178,74][j],ramp(tt,0,.53))-tt*25-900*ramp(t,17.22+j*.09,17.65+j*.09))
   y=346+136*j;rounded(im,(x,y,x+w,y+104),52,ink);circle(im,x+53,y+52,34,['#c4814f','#519d89','#556ba0'][j]);label(im,x+53,y+52,s[0],30,white)
   txt(im,x+104,y+52,s.lstrip(),39,white,'lm')
def brandshot(t):
 im=I.new('RGB',(W,H),'#f7f3eb');k=pop((t-26.94)/.75);s=int(245*k)
 if s>3:tile(im,brand,443-s/2,785-s/2,s,s,s*.25)
 a=im.copy();label(a,443,1005,tr('在路上','OnTrail'),96)
 label(a,443,1149,tr('每一步，都有故事。','Every step tells a story.'),53)
 return I.blend(im,a,ramp(t,27.27,27.95))
trees=[]
for _ in range(250):
 a,b=rng.integers([37,250],[600,1150])
 if land[b,a]>.99 and np.linalg.norm(xy-[a,b],axis=1).min()>22:
  trees.append((a,b,rng.uniform(.7,1.4)))
@cache
def pine(sz):
 a=I.new('RGBA',(96,154));d=D.Draw(a)
 d.ellipse((10,124,90,151),fill=(22,70,30,48));d.rectangle((44,99,51,137),fill='#866341')
 for base,r,top,col in [(126,40,46,'#1d7352'),(98,33,24,'#429764'),(72,25,6,'#70b878')]:
  d.polygon([(48,top),(48-r,base-8),(48,base+2),(48+r,base-8)],col)
  d.polygon([(48,top),(48+r,base-8),(48,base+2)],(20,76,54,175))
 return a.resize((int(sz*.62),sz),I.Resampling.LANCZOS)
def animate(t,video=None):
 if t>=27.55:return brandshot(t)
 if 18.14<=t<21.17:return video
 im=background.copy();u=position(t);st=ramp(t,1.95,4.65);end=ramp(t,22.86,26.22);near=win(t,8.62,11.64,.77)+win(t,12,13.96,.45)
 center=np.mean([pt(position(t+j*.054)) for j in range(-14,15)],axis=0)
 center=mix(np.array([317.,735.]),center,st)
 center=mix(center,np.array([317.,745.]),end)
 scale=mix(1.06,3.26+near*.75+.4*cos(t*1.3),st);scale=mix(scale,1.24,end)
 tilt=mix(.34,.76+.08*sin(t*.68),st)*(1-.90*end)
 spin=mix(-.11,.37*sin(t*.78),st)*(1-end)
 sc=np.array([0.,mix(180.,240.,st)-end*310+640*(1-ramp(t,0,1.29))])
 factor=.14+.86*st*(1-end)
 # keep camera on the inland side at the coastline
 sc[0]= - max(0.,center[0]-461)*1.35*st*(1-end)+max(0.,162-center[0])*1.5*st*(1-end)
 terrain,project=scene(center,scale,spin,tilt,sc,u,64*win(t,0,2.1,.8),factor)
 im.paste(terrain,(0,0),terrain)
 for a,b,z in trees:
  px,py=project(np.array([a,b]))
  ht=int(13*z*scale*factor)
  if ht<9 or px<8 or px>878 or py<185 or py>1770:continue
  pineim=pine(ht)
  im.paste(pineim,(int(px-pineim.width/2),int(py-.9*ht)),pineim)
 if t<3.75:
  y=231-int(ramp(t,2.57,3.71)*420)
  label(im,443,y,tr('一起去山里','Into the hills'),90)
  label(im,443,y+100,tr('麦理浩径第 2 段   /   13.5 km','MacLehose Trail 2   /   13.5 km'),36,'#457a67')
 if 3.58<t<15.3:elevation(im,u,t)
 if 23.7<t<27.1:
  y=int(-165+430*ramp(t,23.7,25.1))
  label(im,443,y,tr('这一程，13.50 公里','13.50 km together'),67)
  label(im,443,y+82,tr('麦理浩径第 2 段','MacLehose Trail 2'),36,'#457a67')
 x,y=project(pt(u))
 if t>3.45:
  for n in range(1,9):
   if u-n*.003<0:continue
   a,b=project(pt(u-n*.003))
   circle(im,a+(-1)**n*4,b,3.4,white)
  circle(im,x,y,17,white);circle(im,x,y,11,orange)
 for mark,k,tm in [(.349,1,9.95),(.479,2,12.74)]:
  if t<tm:continue
  px,py=project(pt(mark));px+=end*(55 if k==1 else -55);age=t-tm
  g=pop(age/.33)*(1-ramp(age,.77,1.39))
  pinSize=(1-g)*(1-ramp(age,1.43,2.15)+end)
  if pinSize>.04:
   circle(im,px,py,15,ink);D.Draw(im).line((px,py,px,py-60),ink,5)
  picture(im,mix(px,443,g),mix(py-81,454,g),125*pinSize+466*g,k,(-6 if k==1 else 6)*(1-g*.3))
 if 6.75<t<9.15 or t>23.88:
  px,py=project(pt(.192));r=35*pop((t-6.75)/.45)
  if r>1:
   circle(im,px,py,r+4,white);circle(im,px,py,r,ink);D.Draw(im).line([(px-r*.5,py),(px-r*.1,py+r*.4),(px+r*.52,py-r*.4)],white,6)
 # project the four walkers onto the same terrain and sort by foot depth
 cast=[]
 for j,i in enumerate([0,1,2,3]):
  off=[-1.5,-.5,.5,1.5][j];beat=t*11+j*1.7
  if t<3.85:
   q=clamp((t-1.38-j*.333)/.935);run=ramp(t,-.48+j*.08,1.11+j*.09)
   sx=mix(-130 if j<2 else 1016,443+off*184,run)
   sy=756+48*cos(j*1.78)
   a,b=project(pt(.008*(3-j)))
   xx=mix(sx,a+off*66,q);yy=mix(sy,b+off*23,q)
   blend=ramp(t,3.35,3.85);ax,ay=project(pt(max(0,u-[.034,0,.061,.09][j])));xx=mix(xx,ax+off*57*(i!=1),blend);yy=mix(yy,ay+off*31*(i!=1),blend)
   cast.append((yy,i,xx,mix(mix(335,154,q),238 if i==1 else 163,blend),mix((-1 if j>=2 else 1)*(1-run)*1.15,-.65,q),beat,(1-q)*.9,sin(q*pi),0,sin(q*pi)*308))
  else:
   meet=ramp(t,22.41,24.97)
   delay=[.034,0,.061,.09][j]*(1-meet)
   a,b=project(pt(max(0,u-delay)))
   gain=win(t,8.65,11.57,.59)+win(t,11.95,14.1,.5)
   amt=1 if i==1 else (1-ramp(t,5.1,6.35)+ramp(t,14.13,15.5))
   stride=min(1,abs(position(t+.07)-position(t-.07))*120)
   dx=project(pt(min(1,u+.014)))[0]-project(pt(max(0,u-.014)))[0]
   yaw=math.tanh(dx/33)*1.22*stride
   n=win(t,9.4,10.96,.41)+win(t,12.34,13.61,.3)
   xx=mix(a+off*(57+40*win(t,14.2,17.8,.74))*(1 if i!=1 else 0),443+off*187,meet)
   yy=mix(b+off*31*(i!=1),1616+32*cos(j*1.8),meet)
   height=mix((238+gain*204 if i==1 else 163),307,meet)
   if i!=1:xx+=math.copysign(980*(1-amt),off);yy+=abs(off)*28
   cast.append((yy,i,xx,height,mix(yaw,.09*sin(t*3+j),meet),beat,stride*(1-meet),0,n if i==1 else 0,0))
 for yy,i,xx,size,angle,beat,walk,jump,lift,air in sorted(cast):
  if size>8:person(im,i,xx,yy,size,angle,beat,walk,jump,lift,air)
 if 6.84<t<8.74:cap(im,tr('打卡成功','Checked in'),477-int(740*(1-win(t,6.84,8.74,.42))),43)
 if 14.7<t<18:bubbles(im,t)
 if 17.6<=t<21.82 and video:
  im=I.blend(im,video,win(t,17.6,21.82,.54))
 for tm in [9.95,12.74]:
  if tm<t<tm+.18:im=I.blend(im,I.new('RGB',(W,H),white),.79*(1-(t-tm)/.18))
 if t>26.84:im=I.blend(im,brandshot(t),ramp(t,26.84,27.54))
 return im
if __name__=='__main__':
 if len(sys.argv)>2:
  a=I.new('RGB',(980,1272))
  for i,t in enumerate([.9,1.93,3.25,4.4,6.98,9.84,10.38,12.95,14.64,17.15,19.65,22.15,23.6,26.2,29]):
   im=animate(t,get(root+'detail.png').resize((W,H)));a.paste(im.resize((196,424)),(196*(i%5),424*(i//5)))
  a.save('p6'+lang+'.jpg',quality=91)
 else:
  enc=encoder('promo-'+lang);stream=pipe(root+'share.mov',4.43,4.3)
  for n in range(900):
   t=n/30;im=animate(t,frame(stream) if 528<=n<657 else None)
   enc.stdin.write(im.tobytes())
  enc.stdin.close();stream.wait();sys.exit(enc.wait())
