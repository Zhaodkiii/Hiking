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
out = here.parents[1] / "HikingAppClient/Features/Plaza"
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

group('boots')
for i in (-1,1):
    x=i*.187
    start=len(points)
    loft([(x,.213,0,.127,.132),(x,.238,0,.148,.143),(x,.254,0,.151,.155),
          (x,.275,0,.144,.16),(x,.297,0,.148,.16),(.175*i,.318,0,.14,.15),
          (.17*i,.337,0,.153,.163),(.168*i,.37,0,.154,.16),(.159*i,.463,.008,.143,.145),
          (.15*i,.578,.003,.149,.168),(.143*i,.729,0,.162,.181),(.14*i,.825,0,.131,.168)],'413e41',32,.009)
    loft([(x,.003,.074,.142,.231),(x,.016,.074,.158,.248),(x,.022,.074,.161,.251),(x,.038,.074,.156,.248),(x,.058,.077,.155,.248),
          (x,.068,.077,.152,.246)],'613921',32,0,.69)
    loft([(x,.06,.076,.15,.241),(x,.083,.077,.151,.246),(x,.124,.072,.148,.232),
          (x,.142,.064,.137,.201),(x,.159,.044,.128,.164),(x,.216,.012,.128,.145),
          (x,.251,.009,.132,.146)],'bc6c2f',32,0,.78)
    for j in range(7):
        for d in [-1,1]:
            box((x+.123*d,.017,-.092+j*.056),(.023,.017,.017),'452820')
    for k in range(12):
        a=2*pi*k/12
        ball((x+.147*sin(a),.068,.078+.246*cos(a)),(.008,.004,.006),'f2b37a',8)
    for j in range(3):
        y=.154+j*.028
        z=[.238,.19,.167][j]
        for sign in (-1,1):
            ball((x+sign*.077,y,z-.032),.015,'f4b454',10)
            rod((x+sign*.073,y,z-.013),(x-sign*.073,y+.021,z-.027),.007,'733416')
    for k in range(start,len(points)):
        xx,yy,zz=points[k]
        theta=.285*i*max(0,1-zz/.6)
        points[k]=(x+(xx-x)*cos(theta)-yy*sin(theta),yy*cos(theta)+(xx-x)*sin(theta)+.035*i*max(0,1-zz/.7),zz)
group('coat')
loft([(0,.429,0,.28,.209),(0,.439,0,.309,.229),(0,.459,0,.314,.233),
      (0,.487,0,.299,.225),(0,.508,0,.31,.229),(0,.561,0,.303,.224),
      (0,.69,0,.274,.218),(0,.782,0,.29,.221),(0,.876,0,.298,.221),
      (0,.928,0,.265,.194),(0,.976,0,.2,.153)],'ffffff',48,.008,.85)
ball((0,.992,-.083),(.323,.114,.249),'f9f4ef',24)
def sleeve(a,b,r,c):
    vec=Vector(b)-Vector(a)
    ball(Vector(a)+vec*.5,(r,vec.length*.5+r*.66,r),c,18,.83,Vector((0,1,0)).rotation_difference(vec))
for mode in ["bare","hold","grip","wave"]:
    for i in (-1,1):
        wave = mode=='wave' and i==-1
        elbow=(.377*i,.669,.035)
        wrist=(.391*i,.563,.183)
        if mode=='hold':
            elbow=(.342*i,.695,.135)
            wrist=(.215*i,.803,.316)
        if mode=='grip':
            elbow=(.331*i,.629,.135)
            wrist=(-.325,.729,.264) if i<0 else (.241,.8,.227)
        if wave:
            elbow=(-.55,.981,.003)
            wrist=(-.68,1.219,.044)
        arm = 'rest' if mode=='wave' and not wave else mode
        group(arm+'Sleeves')
        sleeve((.237*i,.913,0),elbow,.119,'fff9ed')
        sleeve(elbow,wrist,.103,'fffaf2')
        sleeve(elbow,Vector(elbow).lerp(Vector(wrist),.25),.111,'f7f1ea')
        sleeve(Vector(elbow).lerp(Vector(wrist),.85),wrist,.091,'ae9d8e')
        group(arm+'Hands')
        a=Vector(wrist)+(Vector(wrist)-Vector(elbow)).normalized()*.073
        if wave:
            ball(a,(.082,.085,.046),skin)
            for j in range(4):
                u=(j-1.5)
                sleeve(a+Vector((u*.033,.037,0)),a+Vector((u*.052,.139-abs(u)*.025,0)),.019,skin)
            ball(a+Vector((.07,.02,.016)),(.044,.027,.031),skin)
        else:
            ball(a,(.088,.093,.075),skin)
            for j in range(4):
                ball(a+Vector((0,(j-1.5)*.034,.052)),(.063,.023,.03),skin)
            ball(a+Vector((-.041*i,.058,.017)),(.039,.035,.048),skin)
group('body')
ball((0,1.02,.012),(.128,.135,.113),skin)
for i in (-1,1):
    line([(.205*i,.947,.151),(.223*i,.781,.184),(.24*i,.617,.157)],.033,'403a38')
    ball((.226*i,.745,.212),(.044,.04,.018),'bdac89',10,.45)
    rod((i*.08,.57,.23),(i*.165,.645,.211),.01,'78473f')
box((0,.718,.234),(.009,.26,.007),'583e34')
box((0,.913,.25),(.016,.038,.012),'f2cd87')
ball((0,.77,-.273),(.325,.339,.169),'665036',18,.5)
ball((0,.76,-.419),(.24,.153,.063),'b07942',14,.5)
rod((-.36,1,-.32),(.36,1,-.32),.092,'99a87b')
for i in (-1,1):
    ball((i*.319,.65,-.31),(.08,.144,.076),'49584b')
    rod((i*.321,.73,-.31),(i*.321,.871,-.31),.063,'88dadb')
    rod((i*.321,.871,-.31),(i*.321,.91,-.31),.044,'eab445')
group('face')
ball((0,1.36,.039),(.432,.388,.389),skin,64,.906)
for i in (-1,1):
    ball((i*.418,1.322,.04),(.07,.097,.068),skin)
    ball((i*.45,1.323,.072),(.031,.055,.038),'ee865c',12)
ball((0,1.302,.431),(.027,.018,.014),'ffb881')
group('eyes')
for i in (-1,1):
    ball((i*.155,1.366,.411),(.048,.063,.028),'21131a',24)
    ball((i*.154,1.346,.433),(.032,.03,.006),'6c3824',16)
    ball((i*.155,1.367,.437),(.026,.037,.006),'160f14',16)
    ball((i*.143,1.396,.444),.016,'ffffff',10)
    ball((i*.169,1.341,.445),.008,'bb8054',8)
group('brows')
for i in (-1,1):
    line([(i*.101,1.467,.399),(i*.131,1.483,.397),(i*.168,1.49,.385),(i*.201,1.478,.364)],.012,brown,10)
group('smile')
# Curved grin, enamel and tongue. Offset each patch along the face.
def smile_patch(w, top, bottom, z, color):
    vertices,quads=[],[]
    for k in range(25):
        t=k/12-1
        vertices.extend([(t*w,h(t),z-.014*t*t) for h in [top,bottom]])
        j=2*k
        if k: quads.append((j-2,j-1,j+1,j))
    mesh(vertices,quads,color)
smile_patch(.11,lambda t:1.239+.019*t*t,lambda t:1.148+.108*t*t,.419,'63202c')
smile_patch(.084,lambda t:1.235+.013*t*t,lambda t:1.216+.023*t*t,.422,'fff6e8')
smile_patch(.061,lambda t:1.187-.005*t*t,lambda t:1.157+.027*t*t,.424,'ff7869')
for j,col in enumerate(['412835','80422c','281d24']):
    group('hair'+str(j))
    ball((0,1.463,-.057),(.464,.401,.421),col,22)
    for i in (-1,1):
        ball((i*.389,1.477,.112),(.068,.146,.12),col,14)
        if j==1:
            for k in range(4):
                ball((i*(.398+.021*k),1.38-.142*k,.055+.044*k),(.117,.145,.121),col)
            ball((i*.474,.851,.207),(.095,.045,.101),'ffa64b')
            ball((i*.49,.77,.231),(.086,.099,.078),col)
    for k in range(7):
        x=(k-3)*.102
        ball((x,1.657-.38*x*x+.028*sin(k*2),.327-.94*x*x),(.115,.157 if j==0 else .073,.101),col,16,1,Quaternion((0,0,1),-.55))
    if j==0:
        for k in range(5): ball((.146*(k-2),1.783-.03*abs(k-2),.118),.147,col)
group('cap')
# Six-panel crown and curved bill.
loft([(0,1.51,-.04,.46,.416),(0,1.558,0,.488,.459),(0,1.608,0,.496,.463),
      (0,1.739,0,.458,.44),(0,1.836,0,.406,.39),(0,1.925,0,.289,.286),
      (0,1.97,0,.164,.171),(0,1.99,0,.044,.05)],'edf4ff',48)
bill=len(points)
ball((0,1.616,.429),(.46,.023,.278),'c6dbef',42,.71)
for k in range(bill,len(points)):
    x,y,z=points[k]
    points[k]=(x,y,z-.53*x*x-.12*(y+.47))
ball((0,1.986,0),(.038,.017,.038),'c1c5d3')
group('capBadge')
line([(-.109,1.727,.45),(-.04,1.802,.422),(.014,1.754,.447),(.04,1.783,.43),(.112,1.717,.455)],.009,'eaf4fa')
group('hat')
ball((0,1.73,0),(.509,.236,.494),'ffdf9c',24,.68)
ball((0,1.675,0),(.534,.059,.51),'ac6339',24)
start=len(points)
ball((0,1.62,.024),(.622,.032,.607),'ffe4a9',48)
for k in range(start,len(points)):
    x,y,z=points[k]
    points[k]=(x,y,z-.32*x*x-.043*y)
ball((0,1.738,.491),(.048,.042,.017),'ffecb1',12)
rod((-.026,1.725,.511),(0,1.752,.511),.006,'a45f3a')
rod((0,1.752,.511),(.026,1.725,.511),.006,'a45f3a')
group('camera')
for side in (-1,1):
    line([(side*.237,.91,.064),(side*.208,.873,.162),(side*.171,.786,.269)],.012,'4b3940')
    ball((side*.172,.784,.269),.018,'caac70',12)
ball((0,.69,.31),(.197,.119,.079),black,24,.38)
box((-.118,.824,.317),(.046,.016,.039),'b9b5ad')
for z,r,c in [(.396,.11,'b9b5ad'),(.42,.097,'292735'),(.45,.077,'375973')]:
    rod((0,.701,z-.015),(0,.701,z+.025),r,c,24)
for z,r,tone in [(.48,.069,'142634'),(.484,.052,'224348'),(.489,.04,'101523')]:
    rod((0,.701,z-.003),(0,.701,z+.002),r,tone,32)
for k in range(28):
    a=2*pi*k/28
    x,y=.096*cos(a),.701+.096*sin(a)
    rod((x,y,.423),(x,y,.446),.0034,'5e5751',6)
ball((-.022,.728,.493),.011,'b4ffff',10)
ball((.029,.684,.494),.006,'a8cde8',8)
box((0,.817,.323),(.061,.026,.055),'282332')
group('pole')
for i in (-1,):
    rod((i*.448,.012,.407),(i*.336,.847,.272),.014,'423740')
    rod((i*.39,.49,.325),(i*.336,.847,.263),.029,'bd7831')
    ball((i*.448,.055,.402),(.045,.014,.045),black)
group('map')
for i in [-1,0,1]:
    ball((i*.15,.64,.319),(.084,.122,.018),'fff2cf' if i!=0 else 'f3daa2',10,.35,Quaternion((0,1,0),i*.28))
line([(-.17,.58,.342),(-.06,.65,.35),(.03,.62,.351),(.15,.72,.344)],.012,'299968')
for k in range(4):
    line([(x*.02,.562+.044*k+.016*sin(x+k),.345) for x in range(-9,10)],.002,'ceb27e',5)
for x,y in [(-.138,.688),(-.093,.7),(.082,.588),(.038,.572)]:
    rod((x,y-.019,.352),(x,y+.015,.352),.003,'986546')
    rod((x,y,.353),(x,y+.036,.353),.021,'79a054',7,.001)
ball((.148,.715,.355),.021,'df6a43')
for part in ['camera','map']:
    coords=parts[part][0]
    coords[:]=[(x,y-.063,z+.105) for x,y,z in coords]
group('coat')
ball((0,.488,0),(.314,.052,.223),'dfd6ce',24,.71)
for i in [-1,1]:
    sleeve((.078*i,.911,.228),(.182*i,.992,.166),.058,'fcf5ee')
    sleeve((.088*i,.568,.213),(.152*i,.628,.218),.019,'bfb5ad')
    sleeve((.133*i,.943,.203),(.276*i,1.013,.04),.064,'f4f0ee')
group('body')
for i in [-1,1]:
    line([(.104*i,.514,.226),(.176*i,.634,.214),(.192*i,.689,.198)],.009,'452d20')
    rod((i*.213,.703,.196),(i*.238,.835,.193),.028,'4b362d')
    ball((i*.105,.531,.233),(.01,.028,.009),'ce9542')
    ball((i*.113,.948,.248),(.021,.019,.009),'c4ac7a')
    rod((i*.109,.921,.237),(i*.119,.805,.238),.006,'4c3823')
# Zipper teeth, seams and elastic hood cords.
for k in range(15):
    box((.003*(-1)**k,.463+k*.027,.243),(.006,.004,.004),'b6a387')
for i in [-1,1]:
    line([(.164*i,.995,.119),(.226*i,.937,.163),(.242*i,.837,.196)],.034,'4e412d')
    ball((i*.238,.86,.211),(.034,.038,.016),'c6ac81',12,.48)
    for k in range(5):
        ball((i*(.113+k*.016),.53+.026*k,.228-.004*k),.004,'c4b299',8)
group('camera')
for i in (-1,1):
    ball((i*.126,.764,.374),(.035,.018,.04),'454048',12,.44)
    ball((i*.138,.687,.457),(.013,.013,.01),'ddd4aa')
# Fit the head and clothing modules to common pivots.
head_set=['brows','face','smile','eyes','hair0','hair1','hair2','cap','hat','capBadge']
for key,(vertices,_,_) in parts.items():
    if key in head_set:
        vertices[:]=[(.707*x,.72*y,1.548+.726*(z-1.36)) for x,y,z in vertices]
    elif key=='pole':
        vertices[:]=[(x,y,z*1.32) for x,y,z in vertices]
    elif key!='boots':
        vertices[:]=[(x,y,z+.27) for x,y,z in vertices]

# Lake, plaza, distant shore. Keep translucent contact shadows in the client.
group('promenade')
for j in range(13):
    for i in range(-7,8):
        x=i*1.31+(.65 if j%2 else 0)
        box((x,-.065,j*.731-3.89),(.65,.065,.36),pick(['ffd9ad','f9ce9e','ffe1bf','ffd3a6','f8d1ae']))
box((0,-.085,0),(11,.074,5),'b88e71')
for i in range(-5,6):
    x=i*1.84
    box((x,.422,-3.86),(.093,.422,.093),'c3986a')
    box((x,.852,-3.86),(.123,.039,.123),'ffdaa2')
for y in (.28,.664):
    box((0,y,-3.86),(10,.047,.057),'b47548')
for i in (-1,1):
    x=i*3.68
    for s in (-.86,.86):
        for z in (-2.46,-1.941):
            rod((x+s,.02,z),(x+s,.538,z),.055,'434737')
        rod((x+s,.4,-2.46),(x+s,1.12,-2.63),.045,'374442')
    for k in range(3):
        box((x,.49,-2.45+k*.264),(1.1,.045,.12),'d77e37')
        box((x,.668+k*.19,-2.5-k*.03),(1.1,.078,.041),'ef9842')
group('shore')
box((0,-.363,-17),(35,.15,13),'54baca')
for k in range(330):
    x=rand(-15,15);z=rand(-21,-4.2)
    ball((x,-.194,z),(rand(.1,.84),.007,rand(.022,.13)),pick(['a4efde','8cddde','ffefbe','489ebc','68bfd6']),6)
for j in range(3):
    for i in range(-10,11):
        z=-28+j*5
        ball((i*3,0,z),(rand(3,5),rand(2,7-j*1.75),3),pick([['b5d6d5','99c8c8'],['70aca2','80b39e'],['4b976e','8bb956']][j]),10)
for i in range(48):
    ball((i*.8-19,0,-15),(1.45,rand(.65,1.73),1.31),pick(['9dbf37','6b9d38','588f4a','408665','bed94b']),9)
for x,z in [(1.9,-11.9),(-10,-15)]:
    box((x,-.13,z),(1.65,.33,1.4),'be966c')
    for i in range(-1,2):
        rod((x+i*.88,.13,z+.6),(x+i*.88,1.9,z+.6),.093,'bd4025')
    for y,w in [(1.8,1.77),(2.66,1.18)]:
        box((x,y-.18,z),(.67*w,.23,.62*w),'c74825')
        for j in range(6):
            size=w*(1-j*.13)
            box((x,y+j*.113,z),(size,.068,size*.78),'334d57')
        for i in (-1,1):
            rod((x+i*.84*w,y,z+.76*w),(x+i*1.13*w,y+.29,z+.8*w),.114,'334d57',8,.015)
    rod((x,3,z),(x,3.73,z),.118,'e4a53e',8,.01)
group('garden')
greens=['a5bf31','628f23','448442','609d35','c3da39']
for sign in (-1,1):
    x=sign*5.46
    rod((x,0,-2),(x*1.04,4.7,-2),.36,'7f5534',11,.19)
    for k in range(5):
        rod((x,2.6,-2),(sign*rand(.2,6),rand(4.8,6),rand(-3,-1)),.17,'86562b',9,.04)
    for k in range(55):
        u=sign*rand(.15,6.8)
        z=rand(-4,-.8)
        h=rand(4.9,5.65)
        ball((u,h,z),(.76,.5,.72),pick(greens),8)
        length=int(rand(4,9)+abs(u)*1.7)
        tail=(u,h,z)
        for j in range(length):
            p=(u+sin(.22*j)*.24,h-j*.156,z+j*.018)
            if j: rod(tail,p,.012,'71822d',5)
            tail=p
            ball(p,(.063,.184,.046),pick(greens),6,1,Quaternion((0,0,1),.52*(-1)**j))
    for k in range(140):
        z=rand(-3,4.8)
        u=sign*rand(4.65-max(0,z-1)*.89,6.7)
        h=rand(.08,.41)
        ball((u,h-.08,z),(.36,h,.32),pick(greens),7)
        if k%2:
            c=pick(['fff2bf','ff9862','f893ac','ffc226','eb84a1'])
            for t in range(5):
                b=t*pi*.4
                ball((u+.095*cos(b),h*2+.023*sin(b),z+.065*sin(b)),.069,c,6)
            ball((u,h*2+.04,z+.045),.062,'ffd93c',6)
# Generate editable Blender meshes. Bake soft colored light into vertex colors.
from mathutils.bvhtree import BVHTree
# Static ambient blockers: avoid baking interchangeable accessories onto skin.
fixed=['boots','coat','body','face','hair2']
verts,polys,albedo=[],[],[]
for item in fixed:
    pp,ff,cc=parts[item]
    albedo.extend(Vector(tuple(v/255 for v in cc[face[0]])) for face in ff)
    polys.extend(tuple(index+len(verts) for index in face) for face in ff)
    verts.extend(pp)
tree=BVHTree.FromPolygons(verts,polys)
rays=[Vector((cos(k*2.4),sin(k*2.4),k/10-1)).normalized() for k in range(21)]
sun=np.array([.66,-.27,.70])
library={}
for name,(v,f,c) in parts.items():
    geo=bpy.data.meshes.new(name)
    geo.from_pydata(v,[],f)
    geo.update()
    obj=bpy.data.objects.new(name,geo)
    bpy.context.collection.objects.link(obj)
    xyz=np.array(v,dtype='f')
    normals=np.empty_like(xyz)
    geo.vertices.foreach_get("normal",normals.ravel())
    rgb=np.frombuffer(b''.join(c),dtype='u1').reshape(-1,3)/255
    light=(normals@sun)[:,None]
    sky=normals[:,2:3]
    # Restrained shadows on the face, warm edge lights.
    l=.75+.21*light+.09*sky+.095*np.maximum(light,0)
    if name in ['face','eyes','smile']:l=.85+.125*light+.06*sky
    if name in ['promenade','shore','garden']:
        l=.94+.15*light+.06*sky
        if name=='promenade':
            l-=np.maximum(0,np.abs(xyz[:,0:1])-2)*.022
    if name=='face':
        # Warm, wrapped light on cheeks, softer occlusion beneath the lip and chin.
        l+=np.exp(-((xyz[:,2:3]-1.48)/.085)**2)*.056
        l-=np.maximum(0,xyz[:,2:3]-1.6)*.88
        cheek=np.exp(-((np.abs(xyz[:,0:1])-.169)/.074)**2-((xyz[:,2:3]-1.483)/.047)**2)
        rgb=rgb*(1-cheek*.34)+cheek*np.array([1.05,.391,.216])*.34
        l+=.056
    rgb=np.clip(rgb*l + np.maximum(0,light)**10*np.array([.11,.082,.04]),0,1)
    if name not in ['garden','shore','promenade']:
        occ=[]
        bounce=[]
        sunlight=Vector(sun)
        for p,n in zip(xyz,normals):
            nn=Vector(n)
            origin=Vector(p)+nn*.009
            blocked=0
            reflected=Vector((0.,0.,0.))
            for ray in rays:
                weight=ray.dot(nn)
                if weight<=0: continue
                hit,normal,at,distance=tree.ray_cast(origin,ray,.58)
                if distance is not None:
                    blocked+=weight*max(0,1-distance/.24)
                    if normal.dot(sunlight)>0 and tree.ray_cast(hit+normal*.009,sunlight,2)[0] is None:
                        reflected+=albedo[at]*(normal.dot(sunlight)*weight*(1-distance/.58))
                elif ray.z<0:
                    reflected+=Vector((1,.67,.4))*(-ray.z*weight*.24)
            direct=tree.ray_cast(origin,sunlight,2)[2]
            occ.append(min(.43,blocked*.068)+(.067 if direct is not None and nn.dot(sunlight)>.14 else 0))
            bounce.append(tuple(.049*reflected))
        rim=np.clip(normals@np.array([.6,.673,.45]),0,1)[:,None]**3
        rgb=rgb*(1-np.array(occ)[:,None])+rim*np.array([.56,.403,.196])
        rgb+=np.array(bounce)
        if name in ['cap','hat','coat','boots'] or name.endswith('Sleeves'):
            # Hand-painted seam shading on fabric and brushed leather.
            rgb*=1+.024*np.sin(54*xyz[:,2:3]+11*xyz[:,0:1])*np.cos(28*xyz[:,1:2])
        if name in ['cap','hat']:
            panel=np.arctan2(xyz[:,0:1],-xyz[:,1:2])
            rgb*=1-.115*np.exp(-np.square(np.cos(panel*3)*11))
            rgb*=np.clip(.84+(xyz[:,2:3]-1.63)*.54,.76,1)
        if name=='face':
            rgb+=np.array([.086,.028,.013])*(1-np.clip(-normals[:,1:2],0,1))
        rgb+=np.maximum(light,0)**12*np.array([.122,.076,.048])
        rgb+=np.clip(-light,0,1)*np.array([.026,.048,.088])
        rgb=np.clip(rgb,0,1)
    rgba=np.column_stack((np.clip(rgb,0,1)**2.2,np.ones(len(v)))).astype('f')
    col=geo.color_attributes.new(name='Light',type='FLOAT_COLOR',domain='POINT')
    col.data.foreach_set('color',rgba.ravel())
    geo.calc_loop_triangles()
    tri=np.empty(len(geo.loop_triangles)*3,dtype=np.uint32)
    geo.loop_triangles.foreach_get('vertices',tri)
    # Y-up, interleaved positions + packed linear RGBA.
    buf=np.empty(len(v),dtype=[('p','<f4',3),('c','<f4',4)])
    buf['p']=xyz[:,[0,2,1]]*[1,1,-1]
    buf['c']=rgba
    norm=(normals[:,[0,2,1]]*[1,1,-1]).astype('<f4')
    if name not in ['garden','shore','promenade']: library[name]={'vertices':buf.tobytes(),'normals':norm.tobytes(),'triangles':tri.tobytes()}
    if name in ['hair1','hair2','map','hat','pole','waveHands','waveSleeves','restHands','restSleeves','gripHands','gripSleeves','bareHands','bareSleeves']: obj.hide_set(True);obj.hide_render=True
    mat=bpy.data.materials.new(name)
    mat.use_nodes=True
    nodes=mat.node_tree.nodes
    source=nodes.new('ShaderNodeVertexColor')
    source.layer_name='Light'
    shader=nodes.new('ShaderNodeEmission')
    mat.node_tree.links.new(source.outputs[0],shader.inputs[0])
    mat.node_tree.links.new(shader.outputs[0],nodes.get('Material Output').inputs[0])
    geo.materials.append(mat)
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from finish_mobile import finish
finish(library)
(out/'TrailPlaza.meshdata').write_bytes(plistlib.dumps(library,fmt=plistlib.FMT_BINARY))
bpy.context.preferences.filepaths.save_version=0
bpy.ops.wm.save_as_mainfile(filepath=str(here/'TrailPlaza.blend'),compress=True)
print(len(library),'parts',sum(len(x['triangles'])//12 for x in library.values()),'triangles')
