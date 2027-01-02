import bpy,bmesh,math
from math import *
from mathutils import Vector as V, Matrix, Euler, Quaternion
import numpy as np
ctx=bpy.context
scene=ctx.scene
tau=2*pi
def rgb(code):
    if isinstance(code,tuple):return code
    return tuple(((i/255+.055)/1.055)**2.4 if i>10 else i/3294.6 for i in bytes.fromhex(code))
def paint(name,hex,rough=.56,metal=0,grain=0,fuzz=0):
    m=bpy.data.materials.new(name);m.use_nodes=True
    tree=m.node_tree; n=tree.nodes; link=tree.links.new
    bs=n.get("Principled BSDF"); col=rgb(hex)
    bs.inputs['Base Color'].default_value=m.diffuse_color=(*col,1)
    bs.inputs['Roughness'].default_value=rough
    bs.inputs['Metallic'].default_value=metal
    if fuzz:
        bs.inputs['Sheen Weight'].default_value=fuzz
        bs.inputs['Sheen Tint'].default_value=(*tuple(x**.62 for x in col),1)
        bs.inputs['Sheen Roughness'].default_value=.6
    if grain:
        tc=n.new('ShaderNodeTexCoord');tc.location=(-1030,10)
        tex=n.new('ShaderNodeTexNoise');tex.location=(-805,70);tex.inputs['Scale'].default_value=grain
        tex.inputs['Detail'].default_value=2.5;tex.inputs['Roughness'].default_value=.65
        mapping=n.new('ShaderNodeVectorMath');mapping.operation='MULTIPLY';mapping.location=(-1010,355)
        mapping.inputs[1].default_value=(23,22,32)
        link(tc.outputs['Generated'],mapping.inputs[0]);link(mapping.outputs[0],tex.inputs['Vector'])
        bump=n.new('ShaderNodeBump');bump.location=(-305,-175)
        bump.inputs['Distance'].default_value=.65/grain;bump.inputs['Strength'].default_value=.8
        link(tex.outputs[0],bump.inputs['Height']);link(bump.outputs[0],bs.inputs['Normal'])
        tint=n.new('ShaderNodeMixRGB');tint.location=(-390,130)
        tint.inputs[1].default_value=(*(x*.48 for x in col),1);tint.inputs[2].default_value=(*(x*1.48 for x in col),1)
        link(tex.outputs[0],tint.inputs[0]);link(tint.outputs[0],bs.inputs['Base Color'])
    return m
orange=paint("柑橘 • Teddy fleece","ef5e08",.84,0,4.5,.11)
burnt=paint("Orange binding","c94c0b",.8,0,7,.22)
thread=paint("Topstitch","ff9d49",.65)
coal=paint("Heather • charcoal","484145",.81,0,6,.12)
cuff=paint("Turnback • brushed","5b4f50",.8,0,8,.24)
seam=paint("Gabardine seams","392c2b",.77)
sock=paint("Oatmeal knit","baa38b",.84,0,8,.32)
brown=paint("Cocoa rib","593930",.77,0,9,.15)
leather=paint("Leather edge","392623",.6,0,8)
web=paint("Cocoa webbing","65514a",.68,0,13,.13)
trim=paint("Binding","765748",.65,0,8)
gun=paint("Anodised","473b37",.35,.55)
plastic=paint("Buckle nylon","342e2d",.38,.11)
silver=paint("Nickel","afa698",.29,.72)
skin=paint("Peach","f5a16e",.48);skin.node_tree.nodes['Principled BSDF'].inputs['Subsurface Weight'].default_value=.075
def mesh(name,pts,fs,m,sub=0,fix=True):
    me=bpy.data.meshes.new(name);me.from_pydata(pts,[],fs);me.update()
    if fix:
        bm=bmesh.new();bm.from_mesh(me);bmesh.ops.recalc_face_normals(bm,faces=bm.faces[:]);bm.to_mesh(me);bm.free()
    me.polygons.foreach_set('use_smooth',[True]*len(me.polygons))
    ob=bpy.data.objects.new(name,me);scene.collection.objects.link(ob);me.materials.append(m)
    if sub:
        mod=ob.modifiers.new("Soft silhouette","SUBSURF");mod.levels=mod.render_levels=sub;mod.use_limit_surface=False
    return ob
def ball(name,p,r,m,rot=None,n=32):
    if type(r) in (int,float):r=(r,)*3
    bm=bmesh.new();bmesh.ops.create_uvsphere(bm,u_segments=n,v_segments=n//2,radius=1)
    bm.verts.ensure_lookup_table()
    mat=Euler(rot).to_matrix() if rot else Matrix.Identity(3)
    for v in bm.verts:v.co=mat@V(tuple(a*b for a,b in zip(v.co,r)))+V(p)
    me=bpy.data.meshes.new(name);bm.to_mesh(me);bm.free();me.materials.append(m)
    me.polygons.foreach_set('use_smooth',[True]*len(me.polygons))
    ob=bpy.data.objects.new(name,me);scene.collection.objects.link(ob);return ob
def box(name,p,size,m,bevel=.15,rot=(0,0,0)):
    mat=Euler(rot).to_matrix()
    pts=[mat@V([v[i]*size[i]/2 for i in range(3)])+V(p) for v in [(-1,-1,-1),(-1,1,-1),(1,1,-1),(1,-1,-1),(-1,-1,1),(-1,1,1),(1,1,1),(1,-1,1)]]
    ob=mesh(name,pts,[(0,1,2,3),(7,6,5,4),(0,4,5,1),(1,5,6,2),(2,6,7,3),(3,7,4,0)],m)
    if bevel:
        b=ob.modifiers.new('Rolled edge','BEVEL');b.width=bevel;b.segments=4;b.harden_normals=True
        ob.modifiers.new('Normals','WEIGHTED_NORMAL')
    return ob
def curve(name,pts,r,m,cyclic=False):
    cr=bpy.data.curves.new(name,'CURVE');cr.dimensions='3D';cr.resolution_u=5;cr.bevel_depth=r;cr.bevel_resolution=2;cr.use_fill_caps=True
    sp=cr.splines.new('BEZIER');sp.bezier_points.add(len(pts)-1)
    for bp,p in zip(sp.bezier_points,pts):
        bp.co=p[:3];bp.handle_left_type=bp.handle_right_type='AUTO'
        if len(p)>3:bp.radius=p[3]
    sp.use_cyclic_u=cyclic
    ob=bpy.data.objects.new(name,cr);scene.collection.objects.link(ob);cr.materials.append(m)
    return ob
def lathe(name,rows,m,n=48,sub=1,wr=None,power=1,loop=False):
    pts=[];fs=[]
    def sg(t):return copysign(abs(t)**power,t)
    for j,(z,x,y,a,b) in enumerate(rows):
        for i in range(n):
            t=tau*i/n
            d,h=(0,0) if not wr else wr(t,z)
            pts.append((x+sg(sin(t))*(a+d),y-sg(cos(t))*(b+d),z+h))
            if j or loop:
                k=j*n+i;l=j*n+(i+1)%n;fs.append(((k-n)% (n*len(rows)),(l-n)%(n*len(rows)),l,k))
    if not loop:fs.extend([tuple(reversed(range(n))),tuple(range(len(pts)-n,len(pts)))])
    return mesh(name,pts,fs,m,sub,False)
def chain(name,path,r,m,n=16,sub=1,axis=None,power=1):
    vs=[];fs=[];v=V(axis or (1,0,0))
    for j,p in enumerate(path):
        d=(V(path[min(len(path)-1,j+1)][:3])-V(path[max(j-1,0)][:3])).normalized()
        if abs(d.dot(v))>.995:v=d.orthogonal()
        v=(v-d*d.dot(v)).normalized();w=d.cross(v)
        a,b=(r,r) if isinstance(r,(int,float)) else r
        if len(p)>3:a*=p[3];b*=p[3]
        for i in range(n):
            t=tau*i/n
            vs.append(V(p[:3])+v*(a*copysign(abs(cos(t))**power,cos(t)))+w*(b*copysign(abs(sin(t))**power,sin(t))))
            if j:
                k=j*n+i;l=j*n+(i+1)%n;fs.append((k-n,l-n,l,k))
    fs.extend([tuple(reversed(range(n))),tuple(range(len(vs)-n,len(vs)))])
    return mesh(name,vs,fs,m,sub,False)
def tor(name,center,rad,wire,m,n=36):
    x,y,z=center;a,b=rad
    curve(name,[(x+a*sin(tau*i/n),y-b*cos(tau*i/n),z) for i in range(n)],wire,m,True)
def ease(a,b,x):
    t=max(0,min(1,(x-a)/(b-a)));return t*t*(3-2*t)
def rip(t,z):return .148*sin(5*t+z*.41)+.063*cos(7*t-z*.57)+.04*sin(12*t+z*.7)
def coat():
    def wrinkles(t,z):
        w=rip(t,z)+.3*sin(1.62*z+sin(3*t)+2*sin(t))*exp(-((z-61)/6)**2)
        return w,.22*sin(t*3+z*.37)+.28*sin(2*t+.35)
    rows=[(52.4,12,10.3),(52.5,13.4,11.3),(53.1,13.65,11.5),(54.5,13.65,11.2),(55,12.95,9.5),(55.4,13.15,10.4),(56,13.15,9.8),(57.5,13.1,9.9),(59,12.55,9.4),(60.8,11.6,8.65),(62.6,11.8,8.9),(63.4,12.55,9.8),(64.4,13.2,10.5),(65.6,13.18,10.45),(67,12.8,10.2),(70,12.2,9.65),(75,12.2,9.2),(78,12.4,9),(80.8,12.15,8.2),(82.5,10.85,7.45),(84,7,5.55),(84.5,4.1,3.95)]
    lathe('01 • Sherpa pullover',[(z,0,0,x,y) for z,x,y in rows],orange,80,2,wrinkles,.93)
    lathe('02 • Undershirt',[(81,0,0,7,6),(84,0,0,6,5.4),(84.8,0,0,4.4,4.3)],brown)
    lathe("Collar lining",[(81,0,0,8,7.35),(83.25,0,0,8.6,7.62),(85,0,0,6.2,5.82),(85.1,0,0,3.62,3.64)],leather,64,1,lambda t,z:(0,-1.4*cos(t)))
    # hollow hood and rolled rim
    def hoodwr(t,z):return .14*cos(6*t+z*.3),-2.05*cos(t)-1.65*max(0,cos(t))**11+.4*cos(3*t)
    lathe('03 • Folded hood',[(82.8,0,.8,8,7.0),(84,0,.8,11.9,9.2),(86.5,0,.8,12.2,9.4),(88.8,0,.8,10.4,8.45),(89,0,.8,9.8,8.1),(88.4,0,.8,8.8,7.2),(85,0,.8,8,6.7),(83,0,.8,7.9,6.4)],burnt,72,2,hoodwr,1,True)
    path=[]
    for i in range(49):
        t=tau*i/48
        path.append((10.55*sin(t),.35-9.15*cos(t),85.66-1.7*cos(t)-2.27*max(0,cos(t))**10-.65*max(0,-cos(t))**3,1-.47*max(0,cos(t))**9))
    chain('04 • Hood welt',path,1.55,orange,24,2)
    for s in (-1,1):
        curve("Raglan piping",[(s*6,-7,82),(s*9.4,-6.65,78),(s*10.5,-5.85,74),(s*11.2,-5.4,70)],.095,burnt)
    for j in range(3):
        curve("Rib neck", [(-4.8,-5.37,84.4-.47*j),(0,-6.94,84-.47*j),(4.8,-5.37,84.4-.47*j)],.19,brown)
    curve('Zip tape',[(0,-8.4,81.6),(0,-9.03,79),(0,-9.46,76),(0,-9.83,71.7)],.26,burnt)
    for j in range(33):
        z=81-j*.276
        box('Zip teeth',(.065*(-1)**j,-9.14-.152*(81-z),z),(.47,.38,.21),gun,.05)
    box('Zipper slider',(0,-9.19,80.3),(.86,.68,1.05),silver,.21)
    box('Drop pull',(0,-9.65,78.85),(.74,.35,2.05),silver,.15,(-.14,0,0))
    box('Recess',(0,-9.84,78.43),(.32,.08,.64),leather,.035)
def harness():
    for s in (-1,1):
        p=[(s*x,y,z) for x,y,z in [(8,11,80),(8.7,8,82.9),(8.8,5.5,83.55),(8.8,0,84),(8.4,-5,83.6),(7.6,-7.7,81.2),(7.12,-8.64,77),(7.1,-8.85,74),(7.8,-8.42,71),(9.5,-7.65,67.4),(11.7,-5.4,65),(13,-1.5,63),(13,6,61),(11.3,11,58)]]
        chain('Shoulder • padding',p,(2.07,.8),leather,24,2,(1,0,0),.58)
        p2=[(x,y-.72,z+.19) for x,y,z in p[4:10]]
        chain('Shoulder • woven',p2,(1.72,.29),web,24,2,(1,0,0),.48)
        for side in [-1,1]:
            curve('Tape piping',[(x+side*1.38,y-.21,z) for x,y,z in p2],.053,trim)
        box('Keeper',(s*7.05,-9.94,79.65),(2.3,.4,1.28),leather,.17)
        curve('Keeper seam',[(s*6.2,-10.18,79.65),(s*7.9,-10.18,79.65)],.059,trim)
        for x,z,a in [(7.24,74.9,.13),(8.7,69,-.44)]:
            box("Ladder lock",(s*x,-9.9 if z>72 else -9.02,z),(2.17,.76,1.99),gun,.28,(0,s*a,0))
            box("Ladder insert",(s*x,-10.27 if z>72 else -9.39,z),(1.5,.24,1.24),leather,.09,(0,s*a,0))
    chain("Sternum strap",[(i,-10.33+.008*i*i,74.47+.011*i*i) for i in range(-8,9)],(1,.26),web,20,1,(0,0,1),.3)
    for h,dep,scale in [(74.6,-10.97,.85),(61,-10.2,1.05)]:
        box('Buckle plate',(0,dep,h),(6.12*scale,1.03,3.63*scale),plastic,.38)
        box('Quick release',(0,dep-.45,h),(3.43*scale,.75,2.73*scale),gun,.34)
        for s in (-1,1):
            box('Webbing slot',(s*2.13*scale,dep-.52,h),(.58*scale,.36,2.31*scale),web,.15)
        for s in (-1,1):
            curve("Lock • channel",[(s*1.8*scale,dep-1.06,h+1.26*scale),(s*1.08*scale,dep-1.13,h+1.16*scale),(s*.39*scale,dep-1.12,h+.9*scale),(0,dep-1.11,h+.92*scale)],.074,trim)
            box('Polished keeper',(s*2.82*scale,dep-.57,h),(.24*scale,.29,2.68*scale),gun,.11)
        chain('Adjustment tail',[(-2.6,dep+.21,h),(-3.6,dep-.5,h-1.4),(-4.2,dep-1,h-3.2),(-4.55,dep-1.62,h-4.96*scale)],(.78*scale,.15),web,16,1,(1,0,0),.35)
    lathe("Hip belt",[(59.54,0,0,12.9,9.86),(59.65,0,0,13,9.96),(62.34,0,0,13,9.96),(62.47,0,0,12.9,9.86),(62.4,0,0,12.2,9.15),(59.6,0,0,12.2,9.15)],web,72,1,None,.92,True)
    for s in (-1,1):
        box('Belt keeper',(s*7.55,-8.37,61),(1.62,.94,3.49),leather,.21,(0,0,.52*s))
def sleeve(s):
    def folds(t,z):
        w=rip(t,z)+.23*sin(z*1.47+1.51*sin(t)+.6*sin(3*t)+s*.43)*exp(-((z-65)/7)**2)
        return w,.5*cos(t+z*.36)+.19*sin(t*3)
    rows=[(54.1,17,3.6),(54.5,17,4.12),(55.65,16.98,4.59),(57.05,16.75,4.64),(57.4,16.61,4.15),(58.5,16.46,4.3),(59.85,16.18,4.74),(61.2,15.97,4.74),(63.3,15.33,4.36),(65,15.1,4.78),(66.4,14.6,4.46),(67.2,14.4,4.9),(68.7,14.16,4.53),(70.3,13.94,4.82),(73,13.12,4.72),(76,12.2,4.9),(78.8,11.62,4.55),(80.5,11.35,3.71),(82,10.94,1.7),(82.4,10.5,.56)]
    lathe('Fleece • articulated sleeve',[(z,s*x,0,a,a*1.09) for z,x,a in rows],orange,56,2,folds)
    lathe('Cocoa wrist rib',[(z,s*17,0,a,a) for z,a in [(53,2.75),(53.15,3.1),(54.9,3.42),(55.6,3.38)]],brown,144,1,lambda t,z:(.058*cos(36*t),.14*cos(t)))
def trousers(s):
    def folds(t,z):
        h=sin(t*2+.38*z)+.63*sin(t*3)
        w=rip(t,z)+.25*sin(z*1.41+2.02*sin(t+z*.18)+.61*cos(3*t)+.7*s)*exp(-((z-30)/8)**2)+.12*sin(.99*z+2*sin(t)+s)*exp(-((z-45)/7)**2)
        return w,.5*h
    rows=[(21.7,8.42,5.26,5.24),(22.8,8.38,5.8,5.5),(24.7,8.34,5.66,5.3),(25.5,8.2,6.28,5.9),(27.2,8.16,6.32,6.26),(28.35,8.06,6.7,6.28),(29.6,7.93,6.25,5.8),(30.9,7.76,6.12,5.87),(32.6,7.56,6.6,6.36),(34.1,7.3,6.15,6.51),(36.6,7.2,6.1,6.69),(38.3,6.95,6.17,6.9),(41,6.75,6.47,7.3),(43,6.64,6.5,7.6),(46,6.28,6.49,8.27),(49,5.82,6.65,8.9),(52.4,5.45,6.3,7.72),(55,5.52,5.63,6.78),(56.7,5.5,5.1,6.2)]
    lathe("Trail • pant leg",[(z,x*s,0,a,b) for z,x,a,b in rows],coal,64,2,folds,.93)
    lathe("Turned hem",[(z,s*8.44,0,a,a*.94) for z,a in [(20.05,5.1),(20.16,6.48),(20.9,7.1),(23.9,7.2),(25.06,6.84),(25.16,6.48),(24.93,5.48)]],cuff,64,2,lambda t,z:(.17*sin(t*5+.3*z),.49*sin(t+.6+s*.5)+.14*cos(t*4)+.19*sin(3*t+.43*z)))
    for j in [-.24,.24]:
        curve('Felled seam',[(s*(x+a+.045),j,z) for z,x,a,b in rows[2:-2]],.058,seam)
    lathe("Wool • rib knit",[(z,8.6*s,0,a,a) for z,a in [(10,3.65),(14.8,3.54),(17,3.71),(20.5,3.94),(24,4.4)]],sock,128,1,lambda t,z:(.119*cos(t*32+.14*z),.084*cos(t*4)))
def palm(s):
    lathe('Palm',[(z,s*x,y,a,b) for z,x,y,a,b in [(46.83,17,-.13,1.22,2.3),(47.36,17.1,-.15,1.91,2.99),(48.67,17.35,-.13,1.93,3.12),(50,17.3,0,2.07,3.16),(52,17.1,0,2.13,2.67),(54.4,17,0,2.44,2.38),(56,17,0,2.36,2.38)]],skin,32,2)
    ball('Thenar',(s*16.51,-1.64,49.7),(1.73,1.62,2.19),skin)
    chain('Thumb',[(16.4*s,-.85,51.55,.55),(16.3*s,-1.6,50.29,1.3),(15.32*s,-2.59,49.62,1.24),(14.66*s,-3.15,48.34,1),(14.16*s,-3.37,47.12,.93),(14.18*s,-3.4,46.47,.59),(14.18*s,-3.4,46.2,.19)],1.034,skin,16,2)
def finger(s,j):
    y=-2.12+j*1.42;length=[4.7,5.32,4.91,3.88][j]
    chain('Digit %s'%j,[(s*x,y+(j-1.5)*spread,48.8-length*t,r) for x,t,r,spread in [(17.08,0,.96,0),(17.11,.21,1.04,0),(17.2,.41,1,.08),(17.05,.7,.93,.19),(16.59,.97,.89,.26),(16.3,1.09,.77,.28),(16.11,1.15,.52,.28),(16.05,1.18,.21,.28)]],(.94,.74),skin,16,2,(1,0,0))
def props(n):
    if n.startswith('Pole'):
        cork=paint('Natural cork','c2854c',.7,0,7)
        lathe('Cork grip',[(z,0,0,r,r) for z,r in [(-6,1.16),(-5.7,1.42),(-3,1.37),(-2,1.66),(-1,1.36),(1,1.39),(3,1.52),(5,1.6),(5.65,1.68)]],cork)
        ball('Pommel',(0,0,5.58),(1.88,1.96,1.06),plastic)
        curve('Wrist loop',[(0,1.25,5),(0,4,-.5),(0,3.69,-4.74),(0,1.99,-4.33),(0,1.24,4)],.36,web)
        for a,b,w,m in [(-63,-6,.71,plastic),(-18,-16,.76,orange),(-37,-35,1,plastic),(-61,-59,2.7,plastic),(-67,-62,.45,silver)]:
            lathe('Trekking • shaft',[(z,0,0,w*r,w*r) for z,r in [(a,.89),(a+.08,1),(b-.08,1),(b,.89)]],m,24,0)
        box("Lock",(.73,0,-36),(.9,1.6,2.6),gun,.35)
    if n=='CameraProp':
        box('Rangefinder',(0,0,0),(14,5.7,8.7),plastic,.83)
        box('Chrome',(0,0,3.43),(14.1,5.83,1.64),silver,.52)
        box('Grip',(-5.5,-2.43,-.3),(3.4,2,7.63),leather,.64)
        box('Finder',(.5,0,4.64),(4.93,4.8,1.92),plastic,.48)
        ball('Shutter',(-4.69,-.69,4.4),(1.11,1.11,.49),gun)
        lens=paint('Lens • coated','143447',.13,.56)
        for y,w,r,m in [(-3.4,1,3.8,silver),(-5,3.55,3.26,plastic),(-6.66,.52,3.29,gun),(-6.94,.19,2.96,leather),(-7.01,.19,2.59,lens)]:
            chain("Lens • barrel",[(.56,y+j*w,0) for j in [-.5,.5]],r,m,56,0)
        ball('Front element',(.56,-7.08,0),(2.47,.48,2.47),lens)
    if n=='Map':
        paper=paint('Survey map','f3e0b5',.86)
        nodes=paper.node_tree.nodes
        tex=nodes.new('ShaderNodeTexImage');tex.location=(-485,55)
        # Procedural cartography printed along the UV-folded sheet
        W=768;H=512
        y,x=np.mgrid[0:H,0:W];x=x/W;y=y/H
        hill=.44+.2*np.sin(x*13+y*7)+.24*np.cos(y*11-x*3)+.08*np.cos(y*22+x*17)+.022*np.sin(x*59-y*31)
        mask=np.clip(hill,0,1)[:,:,None]
        a=np.ones((H,W,4),'f')
        a[:,:,:3]=np.array([.968,.88,.68])*(1-mask)+np.array([.28,.57,.24])*mask
        a[hill*14%1<.068,:3]*=.59
        a[abs(x-.43-.15*np.sin(y*8+x*2))<.016,:3]=[.27,.62,.72]
        a[(abs(y-.46-.23*np.sin(x*8)-.09*np.cos(x*22))<.01)&(x*32%1<.7),:3]=[1,.17,.042]
        a[(x<.035)|(x>.965)|(y<.052)|(y>.948),:3]=[1,.95,.85]
        img=bpy.data.images.new('Topo • print',W,H);img.pixels.foreach_set(a.ravel());img.pack();tex.image=img
        paper.node_tree.links.new(tex.outputs[0],nodes['Principled BSDF'].inputs['Base Color'])
        ob=mesh("Fold-out topography",[(i*5.8-11.6,(-1)**i*.8,z) for i in range(5) for z in (-8.2,8.2)],[(i,i+2,i+3,i+1) for i in range(0,8,2)],paper,0,False)
        uv=ob.data.uv_layers.new()
        for l in ob.data.loops:uv.data[l.index].uv=(l.vertex_index//2/4,l.vertex_index%2)
        ob.modifiers.new('Paper thickness','SOLIDIFY').thickness=.086
