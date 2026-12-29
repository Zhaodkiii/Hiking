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
@cache
def sprite(i,mode,j,flip):
 a=I.open(f'cast/{i}{mode}{j}.png').convert('RGBA')
 return ImageOps.mirror(a) if flip else a
def human(im,i,x,y,h,mode,j,flip=False,jump=0):
 hh=int(h*1.13);ww=int(hh*.769);a=sprite(i,mode,int(j),flip).resize((ww,hh),I.Resampling.BILINEAR)
 D.Draw(im,'RGBA').ellipse((x-h*.27,y-h*.055,x+h*.27,y+h*.05),(14,50,30,54))
 im.paste(a,(int(x-ww/2),int(y-hh*.929-jump)),a)
def dot(im,x,y,r,c):D.Draw(im).ellipse((x-r,y-r,x+r,y+r),fill=c)
def pin(im,x,y,k,s):
 if s<.04:return
 r=int(49*s);y-=r*1.45
 D.Draw(im).polygon([(x-r*.68,y+r*.5),(x+r*.68,y+r*.5),(x,y+1.46*r)],cream)
 dot(im,x,y,r+4,cream)
 if k in [1,3]:tile(im,photos[1 if k==1 else 2],x-r+3,y-r+3,2*r-6,2*r-6,r)
 else:
  dot(im,x,y,r-3,orange if k==0 else green)
  if k==0:D.Draw(im).line([(x-r*.48,y),(x-r*.11,y+r*.34),(x+r*.51,y-r*.34)],cream,max(1,r//5))
  else:dot(im,x,y,r*.4,cream)
def label(im,x,y,s):
 a=font(32,not s.isascii()).getlength(s)/2+29;rounded(im,(x-a,y-34,x+a,y+34),34,green);txt(im,x,y,s,32,lime)
bg=I.fromarray(np.uint8(np.repeat(np.linspace([6,43,36],[15,74,56],H)[:,None,:],W,1)))
alt=np.array(json.load(open('../../animation/assets/path.json')))[:,2]
stops=[(0,0),(2.85,0),(5,.178),(6.05,.178),(8.0,.32),(9.65,.32),(11.5,.493),(12.55,.493),(15.5,.686),(16.9,.798),(18.1,.798),(20.65,1),(24,1)]
def progress(t):
 for (a,u),(b,v) in zip(stops,stops[1:]):
  if t<=b:return mix(u,v,ramp(t,a,b))
 return 1.
heads=[(0,'一起出发','Hit the trail'),(2.7,'开始记录','Start tracking'),(4.75,'沿途打卡','Check in'),(7.45,'拍下这一刻','Take a photo'),(11.1,'标记地点','Drop a pin'),(12.65,'一路发弹幕','Live trail updates'),(16.25,'留住晚霞','Catch the sunset'),(18.55,'走过的路','Trace your hike'),(21.4,'一路的回忆','Your trail story')]
def screen(t):
 im=bg.copy();u=progress(t);end=ramp(t,18.55,21.2);intro=1-ramp(t,1.35,3.15)
 k=max(i for i,h in enumerate(heads) if t>=h[0]);time=t-heads[k][0]
 tile(im,logo,49,79,62,62,15);txt(im,130,112,'OnTrail',44,anchor='lm',weight=1)
 txt(im,838,112,tr('麦理浩径  ·  第 2 段','MacLehose Trail 2'),28,'#c0dccb','rm')
 title=tr(*heads[k][1:]);y=253+int(34*(1-ramp(time,0,.32)))
 txt(im,46,y,title,87 if en else 100,cream,'lm',2 if en else 4)
 top=int(389+intro*484);bottom=1650
 scale=mix(3.9,1.35,end);scale=mix(scale,1.98,intro)
 pos=pt(u);focus=sum(pt(progress(t+j*.048)) for j in range(-7,8))/15
 cx,cy=mix(focus,np.array([317,818]),end)
 dx=clamp(0)
 ox=max(851-634*scale,min(34,443-cx*scale));oy=max(bottom-1300*scale,min(top-92*scale,1080-cy*scale))
 def at(a):return a*scale+[ox,oy]
 mat=np.float32([[scale*634/1206,0,ox-40],[0,scale*1380/2622,oy-top]])
 arr=cv2.warpAffine(m,mat,(806,bottom-top),flags=cv2.INTER_LINEAR)
 drawu=ramp(t,20.68,22.55) if t>=20.68 else u
 pts=np.int32(at(np.vstack((xy[length<drawu],pt(drawu))))-[40,top])
 if len(pts)>1:
  for width,c in [(int(10*scale+7),(255,255,245)),(int(7*scale+3),(255,102,42))]:cv2.polylines(arr,[pts],False,c,width,cv2.LINE_AA)
 rounded(im,(34,top-6,852,bottom+6),68,'#d8ebc6')
 tile(im,I.fromarray(arr),40,top,806,bottom-top,62)
 for n,(tm,pv) in enumerate([(5,.178),(8.32,.32),(11.52,.493),(17.16,.798)]):
  px,py=at(pt(pv))
  if t>tm and drawu>=pv and 102<px<784 and top+90<py<bottom-8:pin(im,px,py,n,pop((t-tm)/.38)*(1.12-.24*end))
 x,y=at(pos)
 if t>2.48 and t<21.5:
  dot(im,x,y,22,cream);dot(im,x,y,14,orange)
  if u==0 or t>20.6 or any(a<t<a+.82 for a in (5,8.32,11.52,17.16)):
   r=30+92*((t*1.25)%1);D.Draw(im,'RGBA').ellipse((x-r,y-r,x+r,y+r),(255,95,32,int(210*(1-(r-30)/92))),6)
 final=ramp(t,22.32,23.14)
 if t<4 or t>=22.32:
  for j,i in enumerate([0,2,3,1]):
   q=clamp((t-1.15-j*.22)/.97) if t<4 else 1-final
   sx=[130,582,764,361][j];sy=773 if t<4 else 1620
   xx=mix(sx,x,q);yy=mix(sy,y,q)
   h=mix([330,320,300,434][j]*(1 if t<4 else .79),171,q)
   if i!=1 and t<4:h*=1-ramp(t,2.75,3.32)
   if t>=22.32:yy=1620+430*(1-final);xx=sx
   if h<6 or i==1 and 2.78<t<4:continue
   human(im,i,xx,yy,h,'jump' if q else 'idle',round(q*24) if q else int(t*15+i*3)%24,False,math.sin(q*math.pi)*(245 if t<4 else 124)+4*math.sin(t*6+i))
 if 2.78<t<20.69:
  lift=max(win(t,7.65,9.62,.52),win(t,16.52,18.22,.52))
  speed=abs(progress(t+.06)-progress(t-.06));flip=pt(progress(t+.14))[0]<pt(progress(t-.14))[0]
  h=188+125*max(win(t,7.48,9.97,.62),win(t,16.23,18.52,.58))-62*end;h*=1-ramp(t,20.32,20.73)
  if lift>0:human(im,1,x,y-15,h,'photo',round(14*lift))
  elif speed<.0004:human(im,1,x,y-13,h,'idle',int(t*15)%24)
  else:human(im,1,x,y-15,h,'walk',int(24*23*u)%24,flip,abs(math.sin(46*math.pi*u))*9)
 if t<1.22:label(im,443,top+100,tr('四人小队  ·  准备出发','Crew of four  ·  Ready'))
 if 4.98<t<6.5:label(im,443,602,tr('沿途打卡成功','Checked in'))
 if 11.47<t<12.81:label(im,443,600,tr('海湾  ·  已标记','Bay pinned'))
 for a,photo in [(8.32,1),(17.16,2)]:
  r=t-a
  if 0<=r<1.64:
   s=pop(r/.38)*(1-ramp(r,1.22,1.64));w=int(385*s)
   if w>14:
    card=I.new('RGB',(w+24,int(w*.66)+24),cream);tile(card,photos[photo],12,12,w,int(w*.66),12);card=card.convert('RGBA').rotate(5 if photo==1 else -6,expand=True,resample=I.Resampling.BICUBIC)
    im.paste(card,(int(mix(x,438,s)-card.width/2),int(mix(y,546,s)-card.height/2)),card)
   if r<.18:im=I.blend(im,I.new('RGB',im.size,'white'),.94*(1-r/.18)**2)
 if not 12.7<=t<16.3 and 0<t<20.65:
  for a,cn,eng in [(3.17,"小舟：出发啦！","Eli: Here we go!"),(6.1,"白露：前面有片树林","Sam: Trees ahead!"),(10.0,"晓峰：到西湾了","Ray: At Sai Wan!"),(18.48,"云朵：好美的晚霞","Amy: What a sunset!")]:
   if 0<t-a<1.58:
    bx=442+int(880*(1-ramp(t-a,0,.38))-66*(t-a)-840*ramp(t-a,1.25,1.58));label(im,bx,1422,tr(cn,eng))
 if 12.7<=t<16.3:
  s=win(t,14.85,16.3,.35);ww=int(630*s)
  if ww>10:
   hh=int(ww*2.174);left=(886-ww)//2;ty=int(435+990*(1-s));rounded(im,(left-8,ty-8,left+ww+8,ty+hh+8),65,cream);tile(im,comm,left,ty,ww,hh,58)
  for j,(yy,xx) in enumerate(zip([172,200,228,257,285],[169,122,128,155,147] if not en else [155,195,207,204,174])):
   r=t-12.72-j*.31
   if r<0:continue
   crop=comm.crop((43,int(yy*3.8),int(xx*3.8),int((yy+24)*3.8)))
   h=87;w=int(h*crop.width/crop.height);posx=int(mix(917,54+j%2*43,ramp(r,0,.48))-r*11-960*ramp(t,14.55+j*.055,14.92+j*.055))
   tile(im,crop,posx,527+j*103,w,h,44)
  if s>.02:return im
 if t>=22.5:label(im,443,442,tr('已完成  ·  13.50 km','Completed  ·  13.50 km'))
 txt(im,48,1769,('%05.2f'%(13.5*u)),73,cream,'lm',1);txt(im,246,1786,'km',34,lime,'lm')
 data=[(342+i*1.48,1819-v*.35) for i,v in enumerate(alt)]
 D.Draw(im).line(data,'#679782',4)
 if u>.004:D.Draw(im).line(data[:int(u*328)+1],lime,6)
 dot(im,*data[int(u*328)],9,lime)
 return im
if len(sys.argv)>2:
 a=I.new('RGB',(5*208,452*2))
 for i,t in enumerate([.6,1.95,3.75,5.56,8.88,11.9,15.25,17.85,20.3,23.5]):
  im=screen(t);a.paste(im.resize((208,452)),(i%5*208,i//5*452))
 a.save('story'+lang+'.jpg',quality=93)
else:
 proc=sp.Popen(('ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgb24 -s 886x1920 -r 30 -i - -f lavfi -i anullsrc=r=48000:cl=stereo -t 24 -c:a aac -b:a 256k -c:v libx264 -preset veryfast -threads 4 -pix_fmt yuv420p -b:v 10500k -maxrate 10500k -minrate 10500k -bufsize 21M -x264-params nal-hrd=cbr:force-cfr=1 -movflags +faststart OnTrail-V5-'+lang+'.mp4').split(),stdin=sp.PIPE)
 for i in range(720):proc.stdin.write(screen(i/30).tobytes())
 proc.stdin.close();sys.exit(proc.wait())
