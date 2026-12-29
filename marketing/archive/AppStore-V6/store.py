from base import *
p=encoder('store-'+lang)
shots={name:get(root+name+'.png') for name in ('members','profile','route')}
def segment(idx,dur,reader,caption,y,life):
 global prev
 for i in range(30*dur):
  t=i/30
  im=reader(t)
  if idx==2 and t>5.7:
   u=win(t,5.7,9.97,.52);w=int(822+59*u);h=int(433+32*u)
   c=im.crop((26,1382,860,1823));layer=im.copy()
   yy=1382-int(u*21);rounded(layer,(443-w/2-2,yy-3,443+w/2+2,yy+h+4),45,'#abcebf')
   tile(layer,c,443-w/2,yy,w,h,43);im=I.blend(im,layer,u)
  if idx==3:
   u=win(t,.3,3.95,.47);w=int(793+78*u);h=int(w*.941)
   c=shots['members'].crop((78,1178,1128,2168));layer=im.copy()
   yy=858-int(u*44);rounded(layer,(443-w/2-2,yy-3,443+w/2+2,yy+h+4),45,'#abcebf')
   tile(layer,c,443-w/2,yy,w,h,43);im=I.blend(im,layer,u)
  if idx and i<12:im=I.blend(prev,im,ramp(i,0,12))
  if idx==4:
   b=im.copy()
   rounded(b,(47,1495,839,1687),48,ink)
   txt(b,443,1557,tr('一起出发','Hike together'),50,white,weight=1)
   txt(b,443,1632,tr('互动需登录，位置和行程由本人主动共享','Sign in to interact. Sharing is optional.'),32,mint)
   im=I.blend(im,b,ramp(t,.12,.50))
  if caption and .25<t<life:
   a=im.copy();cap(a,caption,y+int((0 if idx==3 else 32)*(1-ramp(t,.25,.67))),42);im=I.blend(im,a,win(t,.25,life,.31))
  p.stdin.write(im.tobytes())
 prev=im
segment(0,4,lambda t:zoom(shots['route'],1+.075*ramp(t,0,4),.5,.50),tr('出发前，先看全程','Explore the route'),305,3.85)
live=pipe('../../animation/assets/'+lang+'/live.mov',3,9)
segment(1,9,lambda t:frame(live),tr('看看山友发来的实时弹幕','Live updates from hikers'),1350,4.8)
live.wait()
share=pipe(root+'share.mov',2.4,10)
segment(2,10,lambda t:frame(share),tr('点头像，查看对方共享的行程','Tap a hiker to see a shared trip'),1260,5.3)
share.wait()
segment(3,4,lambda t:zoom(shots['members'],1,.5,.5),tr('查看队友间的直线距离','See straight-line distances'),172,3.81)
segment(4,3,lambda t:zoom(shots['route'],1.17-.17*ramp(t,0,2.8)),None,0,0)
p.stdin.close();sys.exit(p.wait())
