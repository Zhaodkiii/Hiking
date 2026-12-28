"""Run with Blender 5.2's bpy. Build the editable art library and mobile meshes."""
import math, random, plistlib
from pathlib import Path
import bpy, numpy as np
from mathutils import Vector, Quaternion
from math import pi, cos, sin

random.seed(331)
rand, pick = random.uniform, random.choice
bpy.ops.wm.read_factory_settings(use_empty=True)
here = Path(__file__).resolve().parent
out = here
parts = {}
def group(name):
    global points, faces, colors
    points, faces, colors = parts.setdefault(name, ([], [], []))

def mesh(vertices, polygons, color):
    base = len(points)
    points.extend((x, -z, y) for x,y,z in vertices)
    faces.extend(tuple(base+i for i in f) for f in polygons)
    colors.extend([bytes.fromhex(color)]*len(vertices))

def signed(x,power):
    return math.copysign(abs(x)**power, x)

def ball(center, scale, color, n=14, power=1, rot=None):
    if isinstance(scale,(float,int)): scale=(scale,)*3
    m=max(4,n//2)
    v,f=[],[]
    for j in range(m+1):
        a=pi*(j/m-.5)
        for i in range(n):
            b=2*pi*i/n
            p=Vector([signed(t,power)*s for t,s in zip((cos(a)*sin(b),sin(a),cos(a)*cos(b)),scale)])
            if rot is not None: p=rot@p
            v.append(Vector(center)+p)
            if j<m:
                l=j*n+i
                r=j*n+(i+1)%n
                f.append((l,r,r+n,l+n))
    mesh(v,f,color)

def rod(a,b,r,c,n=10,tip=None):
    d=Vector(b)-Vector(a)
    q=Vector((0,1,0)).rotation_difference(d)
    verts=[Vector(p)+q@Vector((s*sin(2*pi*i/n),0,s*cos(2*pi*i/n)))
           for p,s in ((a,r),(b,tip if tip is not None else r)) for i in range(n)]
    mesh(verts,[(i,(i+1)%n,(i+1)%n+n,i+n) for i in range(n)]+[tuple(reversed(range(n))),tuple(range(n,2*n))],c)

def line(path,r,c,n=8):
    for a,b in zip(path,path[1:]): rod(a,b,r,c,n)
    for p in path: ball(p,r,c,n)

def box(center,scale,color):
    x,y,z=center
    a,b,c=scale
    v=[(x+a*i,y+b*j,z+c*k) for j in [-1,1] for i,k in [(-1,-1),(-1,1),(1,1),(1,-1)]]
    mesh(v,[(0,3,2,1),(4,5,6,7)]+[(i,(i+1)%4,(i+1)%4+4,i+4) for i in range(4)],color)

skin='ffc590'
brown='422330'
sole='382735'
white='fff6d7'
black='242434'
# Shared rig space, feet at y=0. Each item is its own named Blender mesh.
# Boot lasts and trouser legs follow the stance from the ankle to the hip.
def loft(profile, color, n=36, folds=0, power=.9):
    vertices,quads=[],[]
    for k,(x,y,z,w,d) in enumerate(profile):
        for j in range(n):
            a=2*pi*j/n
            r=1+folds*(sin(7*a+y*12)+.53*cos(13*a-8*y))
            vertices.append((x+w*r*signed(sin(a),power),y+folds*sin(3*a+k*.5),z+d*r*signed(cos(a),power)))
            if k:
                l=(k-1)*n+j
                u=(k-1)*n+(j+1)%n
                quads.append((l,u,u+n,l+n))
    quads.extend([tuple(reversed(range(n))),tuple(range(len(vertices)-n,len(vertices)))])
    mesh(vertices,quads,color)


import os
from math import sqrt,exp
out=here.parent
draft=os.getenv('DRAFT')=='1'
def oval(x,y,z,w,h,d,col,a=0,p=1,n=28):
    ball((x,y,z),(w,h,d),col,n,p,Quaternion((0,0,1),a))
def spline(ctrl,num=5):
    p=[np.array(q) for q in ctrl]
    p=[p[0]]+p+[p[-1]]
    out=[]
    for a,b,c,d in zip(p,p[1:],p[2:],p[3:]):
        for j in range(num):
            t=j/num
            out.append(tuple(b+.5*t*(c-a+t*(2*a-5*b+4*c-d+t*(3*(b-c)+d-a)))))
    return out+[tuple(p[-1])]
def sweep(path,col,n=12,steps=5,ratio=1):
    # Rotation-minimising frame along curved displacements.
    sm=spline(path,steps) if steps>1 else path
    vs=[];fs=[]
    axis=Vector((0,0,1))
    for k,(*xyz,r) in enumerate(sm):
        tangent=(Vector(sm[min(len(sm)-1,k+1)][:3])-Vector(sm[max(k-1,0)][:3])).normalized()
        u=tangent.cross(axis)
        if u.length<.001:u=tangent.orthogonal()
        u.normalize()
        axis=u.cross(tangent).normalized()
        for i in range(n):
            a=2*pi*i/n
            vs.append(Vector(xyz)+float(max(r,.0001))*(cos(a)*axis*ratio+sin(a)*u))
            if k:
                l=(k-1)*n+i
                j=(k-1)*n+(i+1)%n
                fs.append((l,j,j+n,l+n))
    fs.extend([tuple(reversed(range(n))),tuple(range(len(vs)-n,len(vs)))])
    mesh(vs,fs,col)
def tuft(path,c,n=8,steps=4):sweep(path,c,n,steps,.74)
def loop(x,y,z,w,h,r,col,p=.29,s=0):
    sweep([(x+w*signed(cos(a),p),y+h*signed(sin(a),p)+s*signed(cos(a),p),z,r) for a in np.linspace(0,2*pi,65)],col,12,1)
def mouth(w,top,btm,dep,col):
    verts=[];quads=[]
    for i in range(41):
        t=i/20-1
        for j in range(4):
            a=j/3
            verts.append((w*t,top(t)*(1-a)+btm(t)*a,dep(t)))
            k=i*4+j
            if i and j:quads.append((k-5,k-4,k,k-1))
    mesh(verts,quads,col)
def adjust(start,fn):
    for i in range(start,len(points)):
        x,z,y=points[i]
        x,y,z=fn(x,y,-z)
        points[i]=(x,-z,y)
def gaze(x,y,z,w,h,d,iris,dx=0,dy=0,c='5b3726'):
    oval(x,y,z,w,h,d,'fff7ee')
    u=x+dx;v=y+dy
    old=next(k for k,val in parts.items() if val[0] is points)
    group(old.split('.')[0]+'.iris')
    oval(u,v,z+d-.003,iris,iris*1.01,.008,'211a20')
    oval(u,v,z+d+.003,iris*.91,iris*.95,.005,c)
    oval(u,v+.001,z+d+.006,iris*.69,iris*.8,.006,'120e14')
    ball((u-iris*.36,v+iris*.41,z+d+.012),iris*.22,'fffdf9',12)
    ball((u+iris*.36,v-iris*.48,z+d+.01),iris*.088,'b8e0ff',8)
    group(old)
exec((here/'hands.py').read_text())
both=(-1,1)
skin='edb79f';rose='d99382';white='f5f1e8';ink='201719';hair='f6f1e9'
coat='493833';trouser='56483f'
group('Carl.suit')
for i in both:
    x=i*.17
    q=len(points)
    oval(x,.043,.09,.121,.038,.214,'291f1f',0,.58)
    oval(x,.079,.083,.118,.072,.212,'372421',0,.7)
    adjust(q,lambda a,b,c:(a+c*.32*i,b,c))
    loft(spline([(i*.18,.087,0,.138,.143),(i*.18,.13,.008,.147,.162),(i*.178,.154,.011,.14,.157),
          (i*.175,.238,.014,.135,.139),(i*.154,.5,.012,.148,.154),(i*.139,.71,0,.158,.173),(i*.124,.85,0,.165,.152)]),trouser,36,.003,.8)
    tuft([(x,.137,.181,.002),(x,.22,.155,.003),(x,.55,.165,.001)],'73625b')
oval(0,.726,.015,.303,.204,.216,trouser,0,.73)
oval(0,.858,.03,.323,.063,.239,'37231b',0,.69)
loop(0,.854,.276,.065,.049,.01,'b19571')
for i in both:oval(i*.16,.854,.25,.02,.071,.021,trouser,0,.4)
oval(0,1.087,.036,.315,.228,.241,'ede2d4',0,.72)
for i in range(3):ball((0,.95+i*.063,.278),.012,'c9b29d')
oval(0,1.056,-.068,.425,.322,.264,coat,0,.74)
for i in both:
    x=.32*i
    loft(spline([(x,.568,.049,.105,.139),(x,.59,.062,.117,.169),(x,.724,.054,.114,.19),(x,1.042,.033,.123,.19),(.29*i,1.205,.012,.17,.23),(.253*i,1.302,-.018,.13,.18),(.243*i,1.346,-.026,.052,.098)]),coat,32,.002)
    tuft([(.161*i,.748,.208,.001),(.216*i,.98,.258,.052),(.29*i,1.101,.249,.081),(.265*i,1.205,.227,.066),(.248*i,1.257,.177,.028)],'58433c',16)
    oval(.09*i,1.074,.315,.079,.076,.043,'1d1519',i*.24,.6)
    tuft([(.013*i,1.083,.363,.004),(.063*i,1.087,.362,.009),(.13*i,1.111,.35,.001)],'413336')
oval(0,1.075,.33,.048,.053,.042,'2b1d20',0,.7)
oval(.359,1.091,.262,.047,.047,.014,'a79c91')
loop(.359,1.091,.278,.035,.035,.005,'e6dcc6',1)
sweep([(-.327,1.248,-.043,.113),(-.443,1.153,.001,.135),(-.498,.933,.049,.119),(-.472,.702,.165,.124),(-.465,.666,.186,.124)],coat,28)
sweep([(-.467,.676,.176,.112),(-.46,.626,.2,.108)],white,24)
sweep([(.333,1.249,-.04,.103),(.461,1.159,.01,.139),(.526,.93,.051,.118),(.555,.83,.19,.12),(.565,.811,.268,.121)],coat,28)
sweep([(.562,.818,.259,.105),(.575,.803,.314,.11)],white,24)
hand(-.455,.574,.208,skin,-1)
caneGrip(skin)
group('Carl.walker')
sweep([(.464,.784,.439,.022),(.497,.798,.446,.022),(.643,.798,.446,.022),(.69,.77,.449,.022),(.677,.693,.454,.018),(.597,.55,.453,.018),(.598,.177,.451,.018)],'736e63',20)
rod((.458,.79,.441),(.504,.795,.443),.028,'513428',24)
ball((.458,.79,.441),.028,'513428',24)
rod((.675,.699,.454),(.681,.718,.452),.023,'be9354',18)
rod((.598,.157,.451),(.598,.441,.451),.026,'9a978e',24)
for i in both:
    for j in both:
        x=.598+i*.112;z=.451+j*.094
        sweep([(.598,.168,.451,.018),(x,.14,z,.014),(x,.067,z,.015)],'716c62')
        ball((x,.065,z),.066,'bbc959',24)
        tuft([(x-.056,.044,z+.031,.002),(x-.032,.076,z+.057,.003),(x+.007,.102,z+.054,.003),(x+.057,.086,z+.026,.002)],'fff3cc')
group('Carl.head')
loft(spline([(0,1.17,.226,.213,.172),(0,1.18,.191,.299,.246),(0,1.211,.172,.337,.284),
 (0,1.296,.161,.331,.303),(0,1.414,.146,.312,.287),(0,1.569,.132,.336,.282),(0,1.761,.11,.314,.285),(0,1.83,.107,.254,.238),(0,1.873,.105,.115,.14)],10),skin,136,0,.555)
for i in both:
    oval(.345*i,1.465,.146,.078,.135,.073,skin,-.13*i,.81)
    oval(.361*i,1.477,.197,.042,.079,.023,'bd7764',-.15*i)
    oval(.355*i,1.452,.219,.022,.042,.013,'db9478')
    tuft([(.066*i,1.451,.432,.005),(.186*i,1.366,.456,.004),(.238*i,1.285,.438,.0005)],'c68978')
    oval(i*.157,1.468,.41,.134,.051,.048,'e2a692',-.06*i)
    tuft([(.055*i,1.462,.449,.002),(.158*i,1.425,.435,.004),(.25*i,1.455,.407,.001)],'c48974')
for j in range(3):
    tuft([(-.226,1.68+j*.034,.392,.0002),(-.13,1.665+j*.034,.401,.003),(0,1.662+j*.034,.405,.004),(.165,1.668+j*.034,.4,.003),(.23,1.688+j*.034,.387,.0003)],'cc9184')
group('Carl.mouth')
mouth(.193,lambda t:1.335+.013*t*t+.007*t,lambda t:1.325+.023*t*t+.007*t,lambda t:.472-.014*t*t,'592824')
for j in range(8):
    x=(j-3.5)*.032
    oval(x,1.331+.017*(x/.193)**2+.007*x/.193,.473-.014*(x/.193)**2,.0159,.0013,.0019,'ebdcc5',0,.48,10) 
group('Carl.eye')
for i in both:
    gaze(.145*i,1.531,.422,.095,.047,.034,.032,-.013*i+.008,.002,'3e7191')
    group('Carl.lids')
    tuft([(.047*i,1.535,.451,.016),(.133*i,1.574,.462,.014),(.19*i,1.573,.459,.014),(.253*i,1.532,.433,.011)],'dda18c',16)
    tuft([(.05*i,1.513,.451,.006),(.146*i,1.493,.458,.013),(.239*i,1.516,.44,.007)],skin,16)
    group('Carl.eye')
group('Carl.nose')
oval(0,1.448,.499,.128,.098,.119,'e79a85',0,.97,60)
group('Carl.glasses')
for i in both:
    loop(.163*i,1.516,.492,.146,.093,.018,'201819',.19,.006)
    rod((i*.296,1.59,.49),(i*.36,1.573,.121),.023,ink,12)
    oval(i*.311,1.585,.481,.031,.032,.022,ink,0,.45)
sweep([(-.051,1.558,.495,.022),(0,1.571,.505,.022),(.051,1.558,.495,.022)],ink,16)
exec((here/'silver.py').read_text())
for i in both:
    group("Carl.brows")
    tuft([(.044*i,1.616,.449,.017),(.103*i,1.649,.442,.032),(.22*i,1.641,.417,.025),(.291*i,1.652,.386,.001)],white,16)
    for j in range(39):
        x=rand(.05,.22);y=1.627+.075*x+rand(-.007,.006)
        tuft([(i*x,y,.464,.0017),(i*(x+.029),y+rand(.011,.025),.453,.0028),(i*(x+.072),y+rand(.022,.062),.42,.0003)],pick(['efe7de','ffffff','e6ddd1']),5,3)
exec((here/"finish.py").read_text())
