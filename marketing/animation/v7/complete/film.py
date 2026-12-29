from PIL import Image as I,ImageDraw as D,ImageFont as F,ImageOps
import numpy as np,cv2,math,sys,os,subprocess as sp,json,functools
cv2.setNumThreads(2)
lang=sys.argv[1] if __name__=='__main__' else 'zh';en=lang=='en'
def tr(a,b):return b if en else a
W,H=886,1920
cache=functools.lru_cache(None)
root='../../assets/'+lang+'/'
m=cv2.cvtColor(cv2.imread(root+'route.png'),cv2.COLOR_BGR2RGB)
def get(f):return I.open(f).convert('RGB')
logo=get('../../assets/brand.png').resize((62,62))
comm=get(root+'comments.png')
album=get('../../assets/album.png')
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
import crew
from PIL import ImageFilter
def human(im,i,x,y,h,yaw,phase=0,lift=0,jump=0,walk=0):
 if h<10:return
 foot=int(h*1.13)
 a=crew.render(i,yaw,phase,lift,min(1,jump/115),walk).resize((int(foot*.769),foot),I.Resampling.LANCZOS)
 shade=I.new('L',(240,60))
 D.Draw(shade).ellipse((17,14,223,46),int(108-65*clamp(jump/105)))
 shade=shade.filter(ImageFilter.GaussianBlur(7)).resize((int(h*.65),int(h*.16)))
 im.paste((12,33,22),(int(x-shade.width/2),int(y-shade.height/2)),shade)
 im.paste(a,(round(x-a.width/2),round(y-foot*.953-jump)),a)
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
alt=np.array(json.load(open('../../assets/path.json')))[:,2]
# Shared time, four individual distances. The two centre columns stay together.
beats=np.array([
 [2.78,0,0,0,0],[4.95,.17,.178,.089,.246],[5.75,.178,.178,.131,.27],
 [7.88,.316,.32,.238,.395],[9.64,.322,.32,.269,.43],
 [11.98,.49,.493,.408,.562],[13.62,.5,.51,.451,.612],
 [15.3,.518,.527,.469,.652],[16.5,.58,.583,.5,.666],
 [18.82,.704,.712,.643,.776],[19.9,.79,.798,.722,.874],
 [20.93,.8,.798,.751,.932],[22.7,.93,.938,.852,1],
 [23.76,1,1,.948,1],[24.76,1,1,1,1],[30,1,1,1,1]])
def distances(t):
 j=min(len(beats)-2,max(0,np.searchsorted(beats[:,0],t)-1))
 a,b=beats[j:j+2];q=clamp((t-a[0])/(b[0]-a[0]))
 return mix(a[1:],b[1:],.3*q+.7*smooth(q))
def deviation(t):return win(t,11.9,16.44,1.19)
def positions(t):
 ps=np.stack([pt(u) for u in distances(t)])
 ps[2]+=[-53*deviation(t),-9*deviation(t)]
 return ps
heads=[(0,'一起出发','Hit the trail'),(2.85,'各有各的步调','Find your pace'),(7.26,'沿途留影','Capture the view'),(10.62,'标记地点','Mark the spot'),(12.73,'偏离提醒','Off-route alert'),(16.48,'同路人的弹幕','Live trail updates'),(19.4,'留住晚霞','Catch the sunset'),(21.85,'终点见','Meet at the finish'),(24.72,'来张合影','One for the album'),(27.42,'一路的回忆','Our trail story')]
def layout(t):
 us=distances(t);ps=positions(t)
 end=ramp(t,26.45,28.12)
 intro=1-ramp(t,1.35,3.15)
 scale=mix(3.15,1.98,intro)+.37*win(t,7.2,10,.78)+.25*win(t,12,16,.7)
 scale=mix(scale+.46*ramp(t,23.45,24.78),1.35,end)
 focus=np.mean([positions(t+j*.075).mean(axis=0) for j in range(-5,6)],axis=0)
 cx,cy=mix(focus,np.array([317,813]),end)
 top=int(389+intro*484)
 ox=max(850-634*scale,min(36,443-cx*scale))
 oy=max(1652-1300*scale,min(top-92*scale,1112+130*win(t,7.1,10.4,.81)-cy*scale))
 actual=ps*scale+[ox,oy]
 # Paired markers are displaced just enough to keep their silhouettes separate.
 team=actual.copy()
 team[0,0]-=43;team[1,0]+=43
 join=ramp(t,23.2,24.76)
 team[3,0]-=8;team[2,0]+=5
 line=np.array([[258,1120],[377,1120],[496,1120],[139,1120]])
 team=mix(team,line,join)
 for iteration in range(6):
  for a,b in [(0,1),(0,3),(1,3),(0,2),(1,2),(2,3)]:
   delta=(team[b]-team[a])/[98,146];d=np.linalg.norm(delta)
   if d<1:
    shift=(1-d)*.5*delta/max(.001,d)*[98,146]
    team[a]-=shift;team[b]+=shift
  team[:,0]=np.clip(team[:,0],104,782)
  team[:,1]=np.clip(team[:,1],top+168,1570)
 return team,actual,scale,ox,oy,top
# Smooth the display offsets while retaining each exact route point.
layouts=[layout(j/30) for j in range(900)]
loc=np.array([v[0] for v in layouts])
def markers(t):
 j=min(899,round(t*30))
 return loc[max(0,j-4):j+5].mean(axis=0)
def warning(im,x,y,k):
 draw=D.Draw(im)
 r=54+13*math.sin(k*7)
 draw.ellipse((x-r,y-20,x+r,y+20),outline='#e65516',width=6)
 rounded(im,(132,493,754,586),29,'#fff0d6')
 draw.rounded_rectangle((132,493,754,586),29,outline='#e7b181',width=3)
 draw.polygon([(172,558),(195,516),(218,558)],'#ad420a')
 txt(im,195,545,'!',27,'white',weight=1)
 txt(im,240,541,tr('偏离参考线约 500 米','About 500 m off route'),33,'#893703','lm',1)
def print_photo(im,src,x,y,w,angle):
 w=int(w)
 if w<30:return
 h=int(.69*w);pad=max(5,int(w*.03))
 card=ImageOps.expand(ImageOps.fit(src,(w,h),I.Resampling.LANCZOS),pad,cream).convert('RGBA').rotate(angle,expand=True,resample=I.Resampling.BICUBIC)
 pos=(int(x-card.width/2),int(y-card.height/2))
 shade=I.new('L',(card.width+60,card.height+60));shade.paste(card.getchannel('A'),(30,30))
 im.paste((11,38,19),(pos[0]-30,pos[1]-17),shade.filter(ImageFilter.GaussianBlur(14)).point(lambda p:p*.30))
 im.paste(card,pos,card)
scene=get('../../../../HikingApp/HikingAppClient/Features/Plaza/Vista2.png')
def portrait(t):
 image=ImageOps.fit(scene,(850,587),centering=(.186,.52))
 for j,x in enumerate([143,330,520,712]):
  human(image,j,x,541,[313,341,306,300][j],(.13 if j<2 else -.13)+.06*math.sin(5*t+j),t*5+j,0,0,0)
 return image
def screen(t):
 im=bg.copy();us=distances(t);u=us[1];end=ramp(t,26.45,28.12)
 tile(im,logo,49,79,62,62,15);txt(im,130,112,'OnTrail' if en else '在路上',44,anchor='lm',weight=1)
 txt(im,838,112,tr('麦理浩径  ·  第 2 段','MacLehose Trail 2'),29,'#c0dccb','rm')
 k=max(i for i,h in enumerate(heads) if t>=h[0])
 v=ramp(t,heads[k][0],heads[k][0]+.34) if k else 1
 def headline(canvas,j,at):
  title=tr(*heads[j][1:]);sz=88 if en else 97
  while font(sz,not en).getlength(title)>786:sz-=1
  txt(canvas,46,at,title,sz,cream,'lm',2 if en else 4)
 if v<1:
  old=im.copy();headline(old,k-1,254-30*v);headline(im,k,284-30*v);im=I.blend(old,im,v)
 else:headline(im,k,254)
 _,actual,scale,ox,oy,top=layouts[round(t*30)];bottom=1650
 team=markers(t)
 def at(a):return a*scale+[ox,oy]
 mat=np.float32([[scale*634/1206,0,ox-40],[0,scale*1380/2622,oy-top]])
 arr=cv2.warpAffine(m,mat,(806,bottom-top),flags=cv2.INTER_LINEAR)
 pts=np.int32(at(np.vstack((xy[length<u],pt(u))))-[40,top])
 if len(pts)>1:
  for width,c in [(int(8*scale+6),(255,255,245)),(int(5*scale+3),(255,102,42))]:cv2.polylines(arr,[pts],False,c,width,cv2.LINE_AA)
 rounded(im,(34,top-6,852,bottom+6),68,'#d8ebc6')
 tile(im,I.fromarray(arr),40,top,806,bottom-top,62)
 for n,(tm,pv) in enumerate([(5,.178),(9.5,.32),(11.98,.493),(21.03,.798)]):
  px,py=at(pt(pv))
  if t>tm and 102<px<784 and top+105<py<bottom-8:pin(im,px,py,n,pop((t-tm)/.38)*(.81+.14*end+.17*win(t,27.64+n*.24,28.51+n*.24,.33)))
 if t>2.74 and t<24.77:
  if deviation(t)>0:
   a=at(pt(us[2]));b=actual[2]
   for q in np.arange(0,1,.13):D.Draw(im).line([tuple(mix(a,b,q)),tuple(mix(a,b,q+.065))],'#d8451b',6)
  for i in range(4):
   x,y=actual[i]
   if t<23.5:
    if np.linalg.norm(team[i]-actual[i])>23:D.Draw(im).line([tuple(actual[i]),tuple(team[i])],cream,4)
    dot(im,x,y,12,cream);dot(im,x,y,8,['#ff9a21','#008a67','#e44424','#136dda'][i])
 if t<25.65:
  for i in [3,2,0,1]:
   x,y=team[i];j=[0,1,2,3][i]
   q=ramp(t,1.14+j*.21,2.13+j*.21)
   sx=[135,340,559,756][i]
   if t<2.8:
    x=mix(sx,x,q);y=mix(782,y,q)
   lift=max(win(t,7.55,9.35,.48),win(t,19.48,21.20,.47)) if i==1 else 0
   h=127+lift*40
   h=mix([310,410,314,306][i],h,q)
   h=mix(h,160,ramp(t,24.37,25.16))
   h*=1-ramp(t,25.22,25.65)
   direction=positions(t+.23)[i]-positions(t-.23)[i]
   speed=ramp(t,2.78,3.1)*clamp(np.linalg.norm(direction)/18)*(1-ramp(t,24.44,24.82))
   yaw=math.atan2(direction[0],abs(direction[1])*.6+5)*speed*(1-lift)+.12*math.sin(t*3+i)*(1-speed)
   if i==2 and deviation(t)>.45 and t<15.6:yaw=-.89+1.74*ramp(t,14.05,15.27)
   phase=2*math.pi*t/[.93,.84,1.01,.74][i]+i*1.4
   human(im,i,x,y,h,yaw,phase,lift,math.sin(q*math.pi)*152,speed*(1-lift))
 if t<1.32:label(im,443,top+100,tr('四人小队  ·  准备出发','Crew of four  ·  Ready'))
 for a,b,cn,eng in [(3.06,4.88,'小舟：我在前面等你们','Eli: I’ll wait up ahead!'),(5.03,6.49,'沿途打卡成功','Checked in'),(6.51,7.82,'白露：前面有片树林','Sam: Trees ahead!'),(11.34,12.65,'海湾  ·  已标记','Bay marked'),(21.82,23.3,'小舟：我到终点啦！','Eli: I made it!'),(23.32,24.77,'晓峰：马上到！','Ray: Almost there!')]:
  if a<t<b:
   layer=im.copy();label(layer,443,551 if a in [5.03,11.34] else 1483,tr(cn,eng))
   im=I.blend(im,layer,win(t,a,b,.22))
 if 12.92<t<15.68:
  layer=im.copy();warning(layer,*team[2],t);im=I.blend(im,layer,win(t,12.92,15.68,.24))
 if 15.7<t<16.65:
  layer=im.copy();label(layer,443,541,tr('回到线路上了','Back on track'))
  im=I.blend(im,layer,win(t,15.7,16.65,.2))
 if 16.45<t<19.48:
  for j,(yy,xx) in enumerate(zip([172,200,228,257],[169,122,128,155] if not en else [155,195,207,204])):
   r=t-16.45-j*.32
   if r<0:continue
   crop=comm.crop((43,int(yy*3.8),int(xx*3.8),int((yy+24)*3.8)))
   h=77;w=int(h*crop.width/crop.height)
   posx=int(98+j%2*87+70*(1-ramp(r,0,.31))-r*14)
   layer=im.copy();tile(layer,crop,posx,464+j*90,w,h,39)
   im=I.blend(im,layer,ramp(r,0,.31)*(1-ramp(t,18.76+j*.09,19.17+j*.09)))
 for a,photo in [(8.15,1),(20,2)]:
  r=t-a
  if 0<=r<1.55:
   s=pop(r/.38)*(1-ramp(r,1.09,1.55))
   x,y=at(pt(.32 if photo==1 else .798))
   print_photo(im,photos[photo],mix(x,443,s),mix(y-55,604,s),372*s,(4 if photo==1 else -4)*s)
   if r<.19:im=I.blend(im,I.new('RGB',im.size,'white'),.75*(1-r/.19)**2)
 if 24.86<t<28.3:
  rise=pop((t-24.86)/.74);fall=ramp(t,27.05,28.30)
  x,y=at(pt(1))
  print_photo(im,portrait(min(t,26.13)),mix(mix(316,443,rise),x+53,fall),mix(1030,y-55,fall),mix(690*rise,77,fall),-3*rise*(1-fall))
  if 26.13<=t<26.38:im=I.blend(im,I.new('RGB',im.size,'white'),.87*(1-(t-26.13)/.25)**2)
 if t>=28.3:
  x,y=at(pt(1));print_photo(im,portrait(26.13),x+53,y-55,77,0)
 if t>=27.78:
  layer=im.copy();label(layer,443,463,tr('四人会合  ·  全程 13.50 公里','All together  ·  13.50 km'))
  im=I.blend(im,layer,ramp(t,27.78,28.2))
 if t>27.42:
  for i in range(4):
   human(im,i,[146,347,544,741][i],1608,[246,287,244,232][i]*pop((t-27.42-i*.11)/.66),.16*math.sin(t*3+i),t*4+i)
 txt(im,48,1769,('%05.2f'%(13.5*u)),68,cream,'lm',1);txt(im,237,1786,'km',34,lime,'lm')
 data=[(342+i*1.48,1819-v*.35) for i,v in enumerate(alt)]
 D.Draw(im).line(data,'#679782',4)
 if u>.004:D.Draw(im).line(data[:int(u*328)+1],lime,6)
 dot(im,*data[int(u*328)],9,lime)
 return im
if __name__=='__main__':
 if len(sys.argv)>2:
  a=I.new('RGB',(6*176,382*3))
  for i,t in enumerate([.6,1.85,2.55,3.65,5.53,7,8.93,10.42,12.2,13.78,15.6,16.05,18.35,20.6,22.7,24.6,26.52,29.3]):
   a.paste(screen(t).resize((176,382)),(i%6*176,i//6*382))
  a.save('output/story-'+lang+'.jpg',quality=95)
 else:
  args='ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgb24 -s 886x1920 -r 30 -i - -i output/mix.wav -c:a aac -ar 48000 -ac 2 -b:a 256k -c:v libx264 -preset fast -threads 4 -pix_fmt yuv420p -b:v 10500k -maxrate 10500k -minrate 10500k -bufsize 21M -x264-params nal-hrd=cbr:force-cfr=1 -movflags +faststart'.split()
  with sp.Popen(args+['output/OnTrail-V7-'+lang+'.mp4'],stdin=sp.PIPE) as proc:
   for i in range(900):proc.stdin.write(screen(i/30).tobytes())
  sys.exit(proc.returncode)
