p='land.py'
s=open(p).read().replace('h=land*(h-5)*.8','h=cv2.GaussianBlur(land,(0,0),12)*(h-5)*.51').replace('1+.32*hx+.24*hy','1+.41*hx+.33*hy').replace('if(s>0.&&s<u+.001)c=vec3(1.,.335,.095);','if(s>0.&&s<u+.001)c=vec3(1.,.335,.095);').replace('25.)discard','25.)discard')
open(p,'w').write(s)
p='promo.py';s=open(p).read().replace('mix(py-81,519,g)','mix(py-81,454,g)').replace('center[0]-494)*0','center[0]-494)*0').replace('1.38-j*.333','1.38-j*.333').replace('q=clamp((t-1.38-j*.333)/.935)','q=clamp((t-1.38-j*.333)/.935)').replace('ramp(t,j*.1,1.32+j*.16)','ramp(t,-.48+j*.08,1.11+j*.09)').replace('mix(180.,240.,st)','mix(180.,240.,st)').replace('1700*(1-ramp(t,0,1.29))','640*(1-ramp(t,0,1.29))').replace('.87+.08*sin(t*.68)','.76+.08*sin(t*.68)').replace('range(-8,9)','range(-14,15)').replace('t+j*.051','t+j*.054').replace('-.90*end','-.90*end').replace('ramp(t,4.6,6.95)','ramp(t,5.1,6.35)').replace('ramp(t,13.96,15.92)','ramp(t,14.13,15.5)').replace('wingzz','').replace('height=mix((238','height=mix((238').replace('a+off*74,q','a+off*66,q').replace("if .01<t<3.75:", "if t<3.75:").replace('sc[0]=min(0.,(center[0]-494)*0) -','sc[0]= -').replace('px,py=project(pt(mark));age','px,py=project(pt(mark));px+=end*(55 if k==1 else -55);age')
s=s.replace('  if t<3.85:', '  if t<3.85:').replace('   cast.append((yy,i,xx,mix(335,154,q),','   blend=ramp(t,3.35,3.85);ax,ay=project(pt(max(0,u-[.034,0,.061,.09][j])));xx=mix(xx,ax+off*57*(i!=1),blend);yy=mix(yy,ay+off*31*(i!=1),blend)\n   cast.append((yy,i,xx,mix(mix(335,154,q),238 if i==1 else 163,blend),')
s=s.replace('def animate(t,video=None):','''trees=[]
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
def animate(t,video=None):''').replace(' if t<3.75:', ''' for a,b,z in trees:
  px,py=project(np.array([a,b]))
  ht=int(13*z*scale*factor)
  if ht<9 or px<8 or px>878 or py<185 or py>1770:continue
  pineim=pine(ht)
  im.paste(pineim,(int(px-pineim.width/2),int(py-.9*ht)),pineim)
 if t<3.75:''')
open(p,'w').write(s)
