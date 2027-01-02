"""Orange Hiker / portrait. Meshes use the studio's centimetre coordinates."""
import math
import random
from math import sin,cos,pi,sqrt,exp,atan2
import bpy
import numpy as np
from mathutils import Vector
from functools import lru_cache

@lru_cache(None)
def rgb(h):
    return tuple(((int(h[i:i+2],16)/255+.055)/1.055)**2.4 for i in (0,2,4))
def mix(c,d,f):
    return tuple(a+(b-a)*f for a,b in zip(c,d))
def material(title,hexcolor,rough=.5,paint=False,sss=0,shine=0):
    color=(*rgb(hexcolor),1)
    m=bpy.data.materials.new("Portrait · "+title)
    m.diffuse_color=color
    m.use_nodes=True
    tree=m.node_tree
    p=tree.nodes.get('Principled BSDF')
    p.inputs['Base Color'].default_value=color
    p.inputs['Roughness'].default_value=rough
    p.inputs['Specular IOR Level'].default_value=.29
    if sss:
        p.inputs['Subsurface Weight'].default_value=sss
        p.inputs['Subsurface Scale'].default_value=.26
    if shine:
        p.inputs['Emission Color'].default_value=color
        p.inputs['Emission Strength'].default_value=shine
    if paint:
        n=tree.nodes.new('ShaderNodeVertexColor')
        n.layer_name="Tint"
        n.location=(-380,160)
        tree.links.new(n.outputs['Color'],p.inputs['Base Color'])
    if title=="Peach skin":
        p.inputs['Subsurface Weight'].default_value=.27
        p.inputs['Subsurface Scale'].default_value=.43
        p.inputs['Subsurface Radius'].default_value=(1,.49,.24)
        p.inputs['Sheen Weight'].default_value=.051
        p.inputs['Sheen Tint'].default_value=(1,.5,.28,1)
        tex=tree.nodes.new('ShaderNodeTexCoord');tex.location=(-1190,-110)
        noise=tree.nodes.new('ShaderNodeTexNoise');noise.location=(-925,-130)
        noise.inputs['Scale'].default_value=93
        noise.inputs['Detail'].default_value=3
        tree.links.new(tex.outputs['Generated'],noise.inputs[0])
        bump=tree.nodes.new('ShaderNodeBump');bump.location=(-315,-280)
        bump.inputs['Strength'].default_value=.23;bump.inputs['Distance'].default_value=.015
        tree.links.new(noise.outputs[0],bump.inputs['Height'])
        tree.links.new(bump.outputs[0],p.inputs['Normal'])
        mottled=tree.nodes.new('ShaderNodeMixRGB');mottled.location=(-70,210)
        mottled.blend_type='SOFT_LIGHT';mottled.inputs[0].default_value=.19
        tree.links.new(n.outputs[0],mottled.inputs[1]);tree.links.new(noise.outputs[0],mottled.inputs[2])
        tree.links.new(mottled.outputs[0],p.inputs[0])
    return m

class Surface:
    def __init__(self):
        self.verts=[]
        self.faces=[]
        self.tints=[]
    def v(self,x,y,z,c=None):
        self.verts.append((x,y,z))
        if c is not None:
            self.tints.append((*c,1))
        return len(self.verts)-1
    def bridge(self,a,b,closed=True,flip=False):
        for i in range(0 if closed else 1,len(a)):
            f=(a[i-1],a[i],b[i],b[i-1])
            self.faces.append(f[::-1] if flip else f)
    def finish(self,title,mat,sub=0):
        mesh=bpy.data.meshes.new(title)
        mesh.from_pydata(self.verts,[],self.faces)
        mesh.materials.append(mat)
        if self.tints:
            attr=mesh.color_attributes.new('Tint','FLOAT_COLOR','POINT')
            attr.data.foreach_set('color',np.array(self.tints,dtype='float32').ravel())
        mesh.polygons.foreach_set('use_smooth',np.ones(len(mesh.polygons),dtype='bool'))
        mesh.update()
        obj=bpy.data.objects.new(title,mesh)
        bpy.context.collection.objects.link(obj)
        if sub:
            md=obj.modifiers.new('Contour','SUBSURF')
            md.levels=md.render_levels=sub
        return obj

# Head cross sections: height, half width, frontal and rear limits.
PS=np.array([[88.40,.05,-7.1,-7.0],[88.65,2.35,-8.44,-4.5],
    [89.1,4.16,-9.94,-1.5],[90,6.33,-11.19,2.1],[91.5,8.3,-12.05,5.2],
    [93.3,9.47,-12.21,7.48],[95.8,9.96,-12.11,9.0],[98.3,10.14,-11.88,9.91],
    [101,10.38,-12.,10.],[104,10.15,-11.83,9.7],[107,9.12,-10.74,8.68],
    [110,7.2,-8.41,6.48],[112,4.75,-6.06,4.06],[113.1,2.36,-3.58,1.58],
    [113.4,.04,-1.1,-.9]])
D=np.gradient(PS[:,1:],PS[:,0],axis=0)
@lru_cache(8192)
def cross(z):
    n=max(0,min(len(PS)-2,int(np.searchsorted(PS[:,0],z))-1))
    dz=PS[n+1,0]-PS[n,0]
    u=(z-PS[n,0])/dz
    w,a,b=PS[n,1:]*(1-u)**2*(1+2*u)+PS[n+1,1:]*u*u*(3-2*u)+dz*u*(1-u)*((1-u)*D[n]-u*D[n+1])
    return float(w),float(a),float(b)
def bell(a,b):
    return exp(-a*a-b*b)
def face(x,z,back=False):
    w,a,b=cross(z)
    m=(a+b)*.5
    if back:
        return m+.5*(b-a)*sqrt(max(0,1-(x/w)**2))
    p=abs(x)
    u=m-.5*(b-a)*(max(0,1-(p/w)**2)**.44)
    u-=.78*bell((p-6.4)/2.9,(z-96.35)/2.3)   # apple
    u+=.35*bell((p-4.8)/2.6,(z-99.72)/2.3)   # orbit
    u+=.31*bell((p-3.8)/.83,(z-95.2)/.72)   # dimple
    u-=.15*bell(p/3.56,(z-91.41)/.92)
    # Nose, rounded alae and underside
    u-=.35*bell(p/1.29,(z-98.46)/1.77)
    r=(p/1.66)**2+((z-97.53)/1.06)**2
    u-=1.66*sqrt(max(.005,1-.797*r)) / (1+exp(min(50,14*(r-1.025))))
    u-=.21*bell((p-1.28)/.37,(z-97.21)/.38)
    u+=.402*bell((p-.88)/.248,(z-96.97)/.16)
    return u
def blush(x,z):
    x=abs(x)
    c=mix(rgb('F5A16E'),rgb('FF7653'),.65*bell((x-6.12)/3.05,(z-96.25)/2.31))
    c=mix(c,rgb('FFBB83'),.37*bell((x-2.6)/4.7,(z-101)/5.5))
    c=mix(c,rgb('C06040'),.22*bell((x-5.26)/2.68,(z-97.8)/.46))
    c=mix(c,rgb('EB7447'),.35*bell((x-3.6)/2.1,(z-94.86)/1.11))
    c=mix(c,rgb('EB6342'),.65*exp(-(x/1.53)**4-abs((z-97.42)/.93)**3))
    c=mix(c,rgb('97392A'),.77*bell((x-.88)/.24,(z-96.97)/.119))
    c=mix(c,rgb('B44827'),.38*bell((x-4.88)/2.57,(z-101.68)/1.12))
    return c

def drive(ob,rig,name,new_verts):
    # All controls are direct single-property dependencies with no Python drivers.
    if not ob.data.shape_keys:
        ob.shape_key_add(name='Basis',from_mix=False)
    key=ob.data.shape_keys.key_blocks.get(name)
    if key:
        for i,p in new_verts.items():
            key.data[i].co+=Vector(p)-ob.data.vertices[i].co
        return
    key=ob.shape_key_add(name=name,from_mix=False)
    for i,p in new_verts.items():
        key.data[i].co=p
    d=key.driver_add('value').driver
    d.type='AVERAGE'
    v=d.variables.new()
    v.name='expression'
    v.type='SINGLE_PROP'
    v.targets[0].id=rig
    v.targets[0].data_path='["'+name+'"]'

def blink_line(x):
    return 98.89+.66*(1.-((abs(x)-4.93)/2.49)**2)

def head(skin,rig):
    mesh=Surface()
    dt=pi/100
    # Three apertures, each surrounded by continuous rings for lids or lips.
    # z steps of .25 from z=73
    holes=[(-32,-4,96,118,-1),(4,32,96,118,1),(-18,18,70,93,0)]
    columns=[i*.25 for i in range(-400,400) if i%4==0 or abs(i)<22]
    rows=[i*.25 for i in range(240,653) if i%4==0 or 372<i<402]
    H={}
    Z=[88.4,88.465,88.55]+[73+.25*i for i in range(63,161)]+[113.22,113.34,113.4]
    for j in rows:
        z=Z[int(j)-60] if j%1==0 else 73+.25*j
        w=cross(z)[0]
        for i in columns:
            if any(l<i<r and lo<j<hi for l,r,lo,hi,_ in holes):continue
            x=w*sin(i*dt)
            front=abs(i)<=50
            H[i,j]=mesh.v(x,face(x,z,not front),z,blush(x,z) if front else rgb('F5A16E'))
    next_col=dict(zip(columns,columns[1:]+columns[:1]))
    next_row=dict(zip(rows,rows[1:]+[999]))
    for i,j in H:
        ip=next_col[i]
        jp=next_row[j]
        ids=[(i,j),(ip,j),(ip,jp),(i,jp)]
        if all(k in H for k in ids):
            mesh.faces.append(tuple(H[k] for k in ids))
    mesh.faces.append(tuple(H[i,60] for i in reversed(columns)))
    mesh.faces.append(tuple(H[i,59+len(Z)] for i in columns))
    poses={}
    for l,r,lo,hi,side in holes:
        pose=poses[{-1:'Blink.R',1:'Blink.L',0:'ClosedSmile'}[side]]={}
        def closing(i,frac,co,si,dz,mult=1):
            if rig is None:return
            x,y,z=mesh.verts[i]
            if side:
                u=x
                tz=blink_line(x)+si*.021
            else:
                u=x*(1.-.19*frac)
                tz=94.04+.94*co*co+.066*si
            t=tz*mult+(1-mult)*(98.89 if side else 94.22)
            # Pull the intermediate support rings along with the rim.
            w=z+frac*(t-Z-dz*mult)
            v=face(u,w)+y-face(x,z)
            pose[i]=(u,v,w)
        bounds=([(i,lo) for i in columns if l<=i<r]+[(r,j) for j in rows if lo<=j<hi]+
                [(i,hi) for i in reversed(columns) if l<i<=r]+[(l,j) for j in reversed(rows) if lo<j<=hi])
        prev=[H[k] for k in bounds]
        if side:
            X=4.93*side
            Z=98.89
            rx=2.49
            upper=2.62
            lower=.96
        else:
            X=0.
            Z=94.97
            rx=4.06
            upper=.37
            lower=3.29
        A=[]
        for i,j in bounds:
            a=atan2((2*j-lo-hi)/(hi-lo),(2*i-l-r)/(r-l))
            co=cos(a); si=sin(a)
            dx=rx*co*(1.+.02*max(si,0))
            dz=upper*si if si>0 else -lower*(-si)**(.74 if side else 1.18)
            if not side and si>0: dz+=.68*co**2*si**.68
            x,z=X+dx,Z+dz+(.095*co if not side else 0)
            A.append((x,z,mesh.verts[H[i,j]],co,si))
        # Continuous geometry rolls progressively into the opening
        for frac in [.12,.24,.36,.48,.60,.72,.8,.87,.925,.96,1.]:
            row=[]
            for x,z,(a,b,c),co,si in A:
                u=a+(x-a)*frac
                w=c+(z-c)*frac
                v=face(u,w)
                color=blush(u,w)
                dis=math.hypot(x-u,z-w)
                if side:
                    v-=.13*exp(-(dis/.21)**2)
                    color=mix(color,rgb('A4492B'),.35*exp(-(dis/.27)**2))
                else:
                    v-=.16*exp(-(dis/.28)**2)
                    color=mix(color,rgb('D8593C'),.67*exp(-(dis/.31)**2))
                row.append(mesh.v(u,v,w,color))
                closing(row[-1],frac,co,si,z-Z)
            mesh.bridge(prev,row);prev=row
        for mult,offset,shade in ([(.99,-.07,.4),(.965,.04,.8),(.96,.31,1)] if side else [(.992,-.09,.36),(.98,.04,.78),(.975,.37,.92),(.96,.66,1)]):
            row=[]
            for x,z,_,co,si in A:
                u=X+(x-X)*mult; w=Z+(z-Z)*mult
                row.append(mesh.v(u,face(u,w)+offset,w,mix(blush(u,w),rgb('451514'),shade)))
                closing(row[-1],1.,co,si,z-Z,mult)
            mesh.bridge(prev,row);prev=row
    obj=mesh.finish('01 · Face sculpt',skin,0)
    if rig is not None:
        for name,delta in poses.items():
            drive(obj,rig,name,delta)

def eye_y(x,z):
    r=((abs(x)-4.93)/2.49)**2
    d=z-98.89
    r+=(d/2.62)**2 if d>0 else (-d/.96)**(2/.74)
    return face(x,z)-.755+.83*r

def oval(mesh,x,z,rx,rz,depth,color,n=72,nrings=12):
    prev=None
    for k in range(nrings,0,-1):
        rad=k/nrings
        row=[]
        for i in range(n):
            t=i*2*pi/n
            u=x+rx*rad*cos(t);w=z+rz*rad*sin(t)
            row.append(mesh.v(u,depth(u,w,rad),w,color(rad,t) if color else None))
        if prev:mesh.bridge(prev,row)
        prev=row
    mesh.faces.append(tuple(prev))

def tube(mesh,samples,sides=10):
    prev=None
    for i,(p,w,h) in enumerate(samples):
        v=Vector(samples[min(len(samples)-1,i+1)][0])-Vector(samples[max(0,i-1)][0])
        up=Vector((0,-1,0))
        ax=v.cross(up).normalized()
        row=[]
        for j in range(sides):
            a=2*pi*j/sides
            row.append(mesh.v(*(Vector(p)+up*(w*cos(a))+ax*(h*sin(a)))))
        if prev: mesh.bridge(prev,row)
        else: mesh.faces.append(tuple(reversed(row)))
        prev=row
    mesh.faces.append(tuple(prev))

def eyes(rig):
    white=material('Porcelain','FFE8D6',.31,sss=.075)
    iris=material('Roasted amber','7F4021',.22,paint=True)
    cornea=iris.node_tree.nodes['Principled BSDF']
    cornea.inputs['Coat Weight'].default_value=.29
    cornea.inputs['Coat Roughness'].default_value=.135
    cornea.inputs['Specular IOR Level'].default_value=.17
    eyelid=material('Lashes','31150F',.57)
    hi=material('Eye shine','FFF7EB',.25,shine=.68)
    brow=material('Espresso','4D281E',.62)
    crease=material('Upper eyelid','B36641',.52)
    hairs=material('Brow hairs','311813',.68)
    for side,suf in [(-1,'R'),(1,'L')]:
        scl=Surface();ir=Surface();lash=Surface();glint=Surface();br=Surface();fold=Surface()
        prev=None
        for k in range(30,0,-1):
            rad=1.03*k/30
            row=[]
            for i in range(120):
                a=2*pi*i/120
                x=side*4.93+2.49*rad*cos(a)
                z=98.89+rad*(2.62*sin(a) if i<60 else -.96*abs(sin(a))**.74)
                row.append(scl.v(x,eye_y(x,z),z))
            if prev:scl.bridge(prev,row)
            prev=row
        scl.faces.append(tuple(prev))
        def blink(obj,surface,part):
            if rig is None:return
            pose={}
            for i,(x,y,z) in enumerate(surface.verts):
                if part in {'lash','fold'}:
                    bx,by,bz=surface.verts[i-i%10]
                    # Translate the whole cross-section of this lash together.
                    t=blink_line(bx)+(.68 if part=='fold' else 0)
                    pose[i]=(x,y+face(bx,t)-face(bx,bz)-.073,z+t-bz)
                else:
                    pose[i]=(x,y+1.35,z)
            drive(obj,rig,'Blink.'+suf,pose)
            if part in ('ir','glint'):
                for key,dx,dz in [('LookX',.43,0),('LookZ',0,.44)]:
                    drive(obj,rig,key,{i:(x+dx,y+eye_y(x+dx,z+dz)-eye_y(x,z),z+dz)
                                      for i,(x,y,z) in enumerate(surface.verts)})
                    shape=obj.data.shape_keys.key_blocks[key]
                    shape.slider_min=-1.
        blink(scl.finish('Sclera.'+suf,white),scl,'sclera')
        def iriscolor(r,a):
            if r>.89:return rgb('260F0B')
            if r<.658:return rgb('160A0A')
            return mix(rgb('3C1A0B'),rgb('A25926'),max(.05,min(.95,.52-.39*sin(a)+.085*sin(a*61.)+.07*cos(a*37.))))
        X=side*4.46; Z=99.56
        oval(ir,X,Z,1.51,1.58,lambda x,z,r:eye_y(x,z)-.024-.087*(1-r*r),iriscolor,128,42)
        blink(ir.finish('Iris.'+suf,iris),ir,'ir')
        for dx,dz,r in [(-.46,.69,.173),(-.13,.79,.057),(.67,-.69,.047)]:
            oval(glint,X+dx,Z+dz,r,r,lambda x,z,r:eye_y(x,z)-.15,None,20,2)
        blink(glint.finish('Catchlights.'+suf,hi),glint,'glint')
        for offset,src in [(0,lash),(.36,fold)]:
            samples=[]
            for i in range(57):
                a=pi*i/56
                x=side*(4.93+2.49*cos(a))
                z=98.89+(2.62+offset)*sin(a)
                r=(.125 if not offset else .046)*sin(a)**.48*(1+.34*cos(a))
                samples.append(((x,face(x,z)-(.12 if offset else .16),z),max(.005,r*.85),max(.005,r)))
            tube(src,samples)
        blink(lash.finish('Lid line.'+suf,eyelid),lash,'lash')
        blink(fold.finish('Upper crease.'+suf,crease),fold,'fold')
        tracks=[]
        for i in range(49):
            t=i/48
            x=side*(2.92+5.30*t)
            z=104.98+.53*t-3.07*t**2.1
            w=.64*(1-t**1.7)**.75*(1-(1-min(t/.092,1))**2)**.5
            tracks.append(((x,face(x,z)-.114,z),.035+w*.51,.014+w))
        tube(br,tracks,16)
        br.finish('Brow.'+suf,brow,1)
        fibers=Surface()
        for row in range(29):
            samples=[]
            for j in range(8):
                u=j/7
                t=.024+row*.029+(.09+.04*math.sin(row*.21))*u
                if t>=1: break
                x=side*(2.92+5.30*t)
                z=104.98+.53*t-3.07*t**2.1
                w=.64*(1-t**1.7)**.75*(1-(1-min(t/.092,1))**2)**.5
                h=-.66+1.36*u+.09*math.sin(.84*row)
                y=face(x,z)-.136-(.035+w*.51)*sqrt(1.-h*h)
                r=.005+.028*math.sin(u*pi)**.68
                samples.append(((x,y,z+h*w),r,r))
            if len(samples)>1: tube(fibers,samples,5)
        fibers.finish('Brow fibers.'+suf,hairs)

def grin():
    mat=material('Smile interior','481619',.79,shine=.028)
    tongue=material('Tongue','C4544B',.53,sss=.07,shine=.068)
    enamel=material('Milk teeth','FFEEE1',.29,sss=.06,shine=.13)
    interior=Surface();tng=Surface()
    prev=None
    for k in range(19,0,-1):
        r=k/18
        row=[]
        for i in range(120):
            a=2*pi*i/120
            x=4.08*r*cos(a)
            z=93.92+2.6*r*sin(a)
            row.append(interior.v(x,face(x,z)+1.24-.81*r*r,z))
        if prev:interior.bridge(prev,row)
        prev=row
    interior.faces.append(tuple(prev));interior.finish('Open smile',mat)
    oval(tng,0,92.32,2.39,1.17,lambda x,z,r:face(x,z)+.37+.37*r*r+.07*bell(x/.34,(z-93)/.65),None)
    tng.finish('Tongue',tongue)
    for k,(x,width) in enumerate([(-2.83,.455),(-1.91,.473),(-.732,.737),(.732,.737),(1.91,.473),(2.83,.455)]):
        tooth=Surface()
        prev=None
        for ri in range(13,0,-1):
            row=[]
            for j in range(48):
                a=2*pi*j/48
                xx=x+width*math.copysign(abs(cos(a))**.31,cos(a))*ri/13
                zz=95.33+.025*xx*xx+.69*math.copysign(abs(sin(a))**.312,sin(a))*ri/13
                row.append(tooth.v(xx,face(xx,zz)+.33+.09*(ri/13)**3+.017*xx*xx,zz))
            if prev:tooth.bridge(prev,row)
            prev=row
        tooth.faces.append(tuple(prev));tooth.finish('Tooth.%d'%k,enamel)

def ears(skin):
    for side,suf in [(-1,'R'),(1,'L')]:
        ear=Surface()
        prev=None
        for r,d,f in [(0.025,1.19,0),(.53,1.03,.13),(.84,.65,.38),(.98,.12,.2),
                      (1.,-.42,.17),(.95,-.97,.13),(.845,-1.34,.10),(.68,-1.4,.23),
                      (.576,-1.20,.49),(.465,-.88,.60),(.22,-.59,.68),(.03,-.52,.66)]:
            row=[]
            for i in range(52):
                a=2*pi*i/52
                dx,dz=2.91*r*cos(a),3.19*r*sin(a)
                dx+=.18*dz
                y=-1.53+.45*dx+d
                if d<-.48:
                    y-=1.06*bell((dx+1.34)/.86,(dz+.33)/.91)
                    y+=.18*bell((dx-.3)/.84,(dz-.44)/1.19)
                row.append(ear.v(side*(11+dx),y,94.93+dz,
                                mix(rgb('F5A16E'),rgb('D65C44'),f)))
            if prev:ear.bridge(prev,row,flip=side<0)
            else:ear.faces.append(tuple(row[::-1] if side>0 else row))
            prev=row
        ear.faces.append(tuple(row[::-1] if side<0 else row))
        ear.finish('Ear.'+suf,skin,0)

def freckles(skin):
    rng=random.Random(523)
    surface=Surface()
    for side in (-1,1):
        for i in range(59):
            x=side*(rng.uniform(.25,5.25) if i<10 else min(9,max(4.65,rng.gauss(6.89,1.17))))
            z=(rng.gauss(98.72,.32) if i<10 else rng.gauss(96.39,.73))
            if (z>=97.8 and abs(x)>1.95) or abs(x)<1.52:continue
            r=rng.uniform(.044,.132)*(.6 if i<10 else 1)
            tint=rng.uniform(.28,.73)
            def c(t,a):
                return mix(blush(x,z),rgb('AD4332'),tint*(1-t**3))
            oval(surface,x,z,r,r*rng.uniform(.68,1.16),
                 lambda u,w,d:face(u,w)-.012+.007*d*d,c,12,4)
    surface.finish('Sun freckles',skin)

def expression(rig):
    # Lift cheeks under the outer lower eyelids and relax them as the smile closes.
    if not rig:return
    for axis in ('LookX','LookZ'):
        rig[axis]=0.
        rig.id_properties_ui(axis).update(min=-1.,max=1.,default=0.)
    for name in ('01 · Face sculpt','Sun freckles'):
        obj=bpy.data.objects[name];coords={}
        for vert in obj.data.vertices:
            x,y,z=vert.co
            if y>=-3:continue
            q=bell((abs(x)-6.14)/2.22,(z-96.02)/1.4)
            if q<.001:continue
            coords[vert.index]=(x-.068*q*(1 if x>0 else -1),y+.32*q,z-.34*q)
        drive(obj,rig,"ClosedSmile",coords)
    for suf,sig in [('L',1),('R',-1)]:
        for pre in ('Brow.','Brow fibers.'):
            o=bpy.data.objects[pre+suf];pts={}
            for v in o.data.vertices:
                x,y,z=v.co
                dz=(.21 if sig>0 else -.115)*bell((abs(x)-4.7)/3,0)
                v.co.y+=face(x,z+dz)-face(x,z);v.co.z+=dz
                pts[v.index]=(x,y+face(x,z-.35)-face(x,z),z-.35)
            drive(o,rig,'Blink.'+suf,pts)
def build(rig=None):
    if rig is not None:
        for name in ('Blink.L','Blink.R','ClosedSmile'):
            rig[name]=0.
            rig.id_properties_ui(name).update(min=0.,max=1.,default=0.)
    skin=material('Peach skin','F5A16E',.48,paint=True,sss=.075)
    head(skin,rig)
    eyes(rig)
    grin()
    ears(skin)
    freckles(skin)
    expression(rig)
