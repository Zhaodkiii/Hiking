"""Chestnut curls. Positions in cm. All fiber patterns follow the lock UVs."""
from math import sin, cos, pi, radians
from mathutils import Vector as V
from random import Random
import numpy as np
import bpy

def color(s):
    return tuple(((int(s[j:j+2],16)/255+.055)/1.055)**2.4 for j in [0,2,4]) + (1,)

def walnut(name, dark, light, gloss=.68, fiber=True):
    m=bpy.data.materials.new("Curls • "+name)
    m.diffuse_color=color(light)
    m.use_nodes=True
    tree=m.node_tree
    p=tree.nodes.get('Principled BSDF')
    p.inputs['Roughness'].default_value=gloss
    p.inputs['Base Color'].default_value=color(light)
    p.inputs['Specular IOR Level'].default_value=.22
    if not fiber: return m
    def new(typ,x,y):
        a=tree.nodes.new("ShaderNode"+typ)
        a.location=x,y
        return a
    def link(a,s,b,t):
        tree.links.new(a.outputs[s],b.inputs[t])
    uv=new('TexCoord',-1140,200)
    stretch=new('VectorMath',-920,200)
    stretch.operation='MULTIPLY'
    stretch.inputs[1].default_value=(106.,4.8,1.)
    link(uv,'UV',stretch,0)
    n=new('TexNoise',-700,200)
    n.inputs['Detail'].default_value=3
    n.inputs['Scale'].default_value=1
    link(stretch,0,n,'Vector')
    cr=new('ValToRGB',-475,200)
    r=cr.color_ramp
    for e,x,c in zip(r.elements,[.375,.625],[dark,light]):e.color=color(c);e.position=x
    link(n,'Fac',cr,'Fac')
    link(cr,'Color',p,'Base Color')
    b=new('Bump',-380,-120)
    b.inputs['Strength'].default_value=.22
    b.inputs['Distance'].default_value=.125
    link(n,'Fac',b,'Height')
    link(b,0,p,'Normal')
    p.inputs['Anisotropic'].default_value=.35
    return m

class Locks:
    def __init__(self):
        self.v,self.f,self.uv=[],[],[]
    def ring(self, pts, j, v, u0):
        base=len(self.v)
        self.v.extend(pts)
        M=len(pts)
        if not j:return
        for k in range(M):
            a=base+k
            b=base+(k+1)%M
            self.f.append((a-M,b-M,b,a))
            u=k/M+u0;w=(k+1)/M+u0
            self.uv.extend(((u,j*v-v),(w,j*v-v),(w,j*v),(u,j*v)))
    def finish(self,name,material):
        me=bpy.data.meshes.new(name)
        me.from_pydata(self.v, [], self.f)
        me.update()
        me.polygons.foreach_set("use_smooth", np.ones(len(self.f),dtype=np.bool_))
        me.uv_layers.new(name='Strand flow').data.foreach_set('uv',np.asarray(self.uv,dtype='f').ravel())
        o=bpy.data.objects.new(name,me)
        bpy.context.collection.objects.link(o)
        me.materials.append(material)
        return o

def build():
    from fiber import Groom
    groom=Groom()
    rng=Random(229)
    rand=rng.uniform
    # A continuous dark underlayer follows the temples, nape and dome.
    cap=Locks()
    for j in range(23):
        pts=[]
        for k in range(80):
            a=2*pi*k/80
            elev=-.185+.79*cos(a)
            b=elev+(pi/2-elev)*max(j-2,0)/20
            q=[.52,.87,1][j] if j<2 else 1+.017*cos(19*a+sin(b*8))+.02*cos(11*a-2*b)
            pts.append((13.45*sin(a)*cos(b)*q, .6-14.3*cos(a)*cos(b)*q,101+14.4*sin(b)+(1.2 if j<2 else 0)))
        cap.ring(pts,j,1/22,0)
    cap.finish("Hair • 01 | Undercoat",walnut('Root','100704','381D11'))
    curls=Locks()
    wisps=Locks()
    def lock(keys,front=False):
        xyz=[V(p[:3]) for p in keys]
        radii=[p[3] for p in keys]
        M=44 if front else 34
        N=(len(keys)-1)*(6 if front else 5)
        phase=rand(0,2*pi)
        twist=rand(-.75,.75)
        offset=rand(0,1)
        def sample(s,x):
            t=s*(len(x)-1)
            i=min(int(t),len(x)-2)
            f=t-i
            a,b,c,d=(x[max(0,min(n,len(x)-1))] for n in range(i-1,i+3))
            return b+((c-a)+(2*a-5*b+4*c-d+((b-c)*3+d-a)*f)*f)*(.5*f)
        def contour(t,a):
            u=a+twist*t+.12*sin(phase+t*6)
            return 1+.104*sin(3*u+phase)+.047*sin(6*u+phase*.3)+.061*cos(9*u+phase)+.025*cos(15*u-phase)
        path=[]
        # Parallel transport keeps the groom continuous as the curve turns.
        for j in range(N+1):
            t=j/N
            c=sample(t,xyz)
            d=(sample(min(1,t+.002),xyz)-sample(max(0,t-.002),xyz)).normalized()
            e=d.orthogonal().normalized() if not j else prev.rotation_difference(d)@e
            g=d.cross(e)
            prev=d
            r=max(.003,sample(t,radii))
            path.append((c,e,g,r))
            pts=[]
            for k in range(M):
                a=k*2*pi/M
                pts.append(c+(e*cos(a)+g*sin(a))*r*.84*contour(t,a))
            curls.ring(pts,j,1/N,offset)
        groom.add(path,front,phase,twist)
        # Preserve the coarse groom seed regardless of the added fine fibers.
        for h in range(18 if front else 11):
            if h==(9 if front else 5):
                state=rng.getstate()
            a0=rand(0,2*pi)
            shift=rand(-.22,.22)
            fly=rand(.05,.3) if h>1 else rand(.45,1.04)
            thick=rand(.013,.046) if h else .038
            for j,(c,e,g,r) in enumerate(path):
                t=j/N
                a=a0+shift*t-twist*t+.075*sin(phase+t*6)
                rad=r*contour(t,a)-.065+fly*sin(pi*t)**.7
                pt=c+(e*cos(a)+g*sin(a))*rad
                pts=[pt+(e*cos(k*pi/2)+g*sin(k*pi/2))*thick*(.04+sin(pi*t)**.38) for k in range(4)]
                wisps.ring(pts,j,1/N,0)
        rng.setstate(state)

    # Silhouette in landmark space of the 1024 x 1536 front reference, Y in cm.
    def bang(*keys):
        lock([((x-526)/12.4,y,(1507-z)/12.4,r/12.4) for x,z,y,r in keys],True)
    for side in [-1,1]:
        def mirror(*ps):
            lock([(x*side,y,z+(.24 if side<0 else 0),r) for x,y,z,r in ps],True)
        mirror((9,-3,105,1),(10,-4,101,1.9),(10,-4.4,98,1.55),(9.8,-4.4,96.5,1.15),(9.5,-4,95.1,.01))
        mirror((8,-6,109,.3),(10.8,-6,106.2,2.1),(11.7,-5.1,102.9,2.3),(11,-4.9,100,1.8),(10.8,-4.5,98.2,.03))
        mirror((8,-4,107,.2),(10.3,-6,106.5,1.9),(12.8,-6,104,2.05),(13.15,-5,101.9,1.6),(12.2,-5.4,100,.8),(11.9,-6,100.5,.01))
    bang((492,104,-7,8),(470,150,-10,28),(429,180,-10,28),(387,181,-10,20),(373,158,-10,10),(387,148,-9,.4))
    bang((570,124,-8,5),(532,135,-10,28),(488,148,-11,30),(443,149,-12,32),(415,124,-11,22),(432,102,-9,11),(459,109,-9,.3))
    bang((534,127,-8,8),(554,112,-9,29),(564,149,-10,30),(546,180,-11,18),(527,184,-11,10),(519,180,-11,.3))
    bang((455,134,-9,2),(493,115,-12,23),(529,131,-12.5,29),(537,165,-12.5,22),(519,193,-12,13),(502,194,-12,6),(502,183,-12,.2))
    bang((538,135,-7,8),(565,103,-9,25),(600,111,-9,28),(607,138,-8,21),(587,152,-8,10),(576,136,-8,.2))
    bang((437,156,-7,5),(391,130,-8,24),(393,98,-7,26),(424,85,-6,18),(455,102,-7,13),(453,129,-8,.1))
    bang((595,150,-8,7),(639,153,-7.5,28),(680,186,-7,25),(713,193,-5,15),(738,179,-4,8),(740,161,-3,.2))
    bang((436,139,-6,8),(392,153,-8,25),(357,189,-7,27),(328,199,-5,19),(311,178,-4,7),(319,161,-3,.3))
    bang((474,123,-6,10),(477,74,-5,29),(508,52,-4,24),(540,62,-4,16),(546,90,-5,12),(533,96,-5,.3))
    bang((537,118,-4,4),(565,78,-3,22),(602,56,-2,20),(626,75,-2,17),(623,102,-3,12),(598,118,-4,.3))
    # Lighter wisps over the side silhouette.
    bang((392,99,-3,1),(374,122,-4,13),(340,136,-4,11),(318,127,-3,6),(311,108,-2,.1))
    bang((675,198,-1,3),(685,228,-2,22),(715,263,-2,16),(742,257,0,5),(755,237,0,.1))
    bang((410,113,-3,3),(394,88,-3,13),(401,52,-2,9),(419,47,-1,5),(438,64,-1,.1))
    bang((439,84,2,2),(452,64,1,13),(462,37,2.4,10),(484,19,3.4,3),(496,23,4.2,.1))
    bang((612,101,-1,3),(645,95,-1,11),(660,78,1,9),(657,56,1,4),(642,48,1,.2))
    prior=rng.getstate()
    bang((364,208,1,2),(342,237,1,11),(322,271,2,15),(302,276,3,10),(287,264,4,6),(285,247,5,.1))
    bang((420,87,1,2),(419,67,2,9),(441,49,3,8),(465,58,4,5),(482,81,4,.1))
    bang((514,72,-6,2),(549,27,-3.5,12),(590,35,-.7,7),(604,50,1,.2))
    bang((619,102,-1,3),(645,116,-1,20),(680,126,-1,17),(707,136,-1,11),(720,157,-1,6),(715,178,-1,.2))
    rng.setstate(prior)
    # Tiers of curled locks around both temples, the occiput and the nape.
    for tier,(count,base,stop,R,H,S) in enumerate([
        (8,117,243,10.8,94.5,.82),(11,74,286,13.4,99.9,.90),
        (13,59,301,14.4,104.1,1.04),(12,54,306,13.3,108.5,1.08),
        (10,51,309,10.4,112.3,1.05),(6,65,295,6,115.2,.91)
    ]):
        for i in range(count):
            theta=radians(base+(stop-base)*i/(count-1)+rand(-4,4))
            a=V((sin(theta),-cos(theta),0))
            b=V((cos(theta),sin(theta),0))
            p=V((0,.8,H+rand(-.8,.8)))+a*(R+rand(-.52,.52))
            s=S*rand(.91,1.12)
            direction=1 if (theta<pi)^(rng.random()<.21) else -1
            if tier==2 and i==0: direction=1
            b*=direction
            if tier>=4:
                style=[(-2,-4,-3,.2),(-2,-.9,-.5,2.15),(-.68,.7,1.65,2.17),(1.7,.8,2.1,1.68),(3.3,.9,.48,1.03),(2.8,1.18,-1.2,.38),(2.12,1,-1.44,.02)]
            elif (i+tier*2)%3 and tier>0:
                style=[(-3,-3,2,.3),(-2,-.6,1.4,2.02),(-.6,.6,-.2,2.35),(1.35,1.26,-1.33,1.86),(3.58,1.28,-1.08,1),(4.75,.95,.6,.46),(4.75,1,1.54,.01)]
            else:
                style=[(-2,-3,3,.3),(-1.5,-.8,1.6,2.25),(.15,.55,-.43,2.34),(2.35,.9,-1.7,1.7),(4.35,.95,-.6,.98),(4.36,1.3,.88,.53),(3.23,1.69,1.26,.02)]
            # Vary the rear sweep as the curls fall toward the occiput.
            if tier in (1,2,3) and i%4==2 and i>2 and i<count-2:
                style=[(-1,-3,3,.2),(1,-.75,2.4,1.88),(2,.35,.2,2.2),(1.14,1.25,-1.58,1.74),(-1.2,1.7,-2.7,1),(-2.6,1.2,-1.5,.55),(-2.8,.75,-.65,.01)]
            drift=rand(-.4,.4)
            lock([(*(p+s*(a*v+b*u+V((0,0,w+drift*u)))),s*t) for u,v,w,t in style])
    # The nape is brushed down in shorter crescent curls.
    for i in range(9):
        theta=radians(120+i*15)
        a=V((sin(theta),-cos(theta),0))
        b=V((cos(theta),sin(theta),0))
        p=V((0,.8,95.4+abs(i-4)*.23+rand(-.3,.3)))+a*(12+rand(-.3,.3))
        lock([(*(p+a*v+b*u+V((0,0,h))),r) for u,v,h,r in
             [(0,-1,2,.02),(-1,.4,1,1.8),(-.66,.23,-1,2.05),(.46,-1,-3.7,1.62),(.2,-2.15,-4.9,.9),(-.78,-3.15,-5.15,.02)]])
    # Crown pinwheel
    for n in range(4):
        theta=n*1.571+.3
        a=V((sin(theta),cos(theta),0))
        b=V((cos(theta),-sin(theta),0))
        lock([(*(V((0,0,115.75))+a*v+b*u+V((0,0,h))),r) for u,v,h,r in
             [(-2,1,-2,.1),(-2,1,0,1.65),(1,2,1.45,2.22),(3.1,3.75,1.05,1.75),(4,5,-.2,.9),(3.55,5.5,-1,.01)]])
    curls.finish("Hair • 02 | Sculpted locks",walnut('Chestnut','150808','613629'))
    groom.finish()
    # wisps.finish("Hair • 03 | Loose fibers",walnut('Flyaways','331507','613425',.53,False))
