"""Centimetre scale, editable procedural outdoor equipment. Front faces -Y."""
from math import pi,sin,cos,exp,copysign
import bpy
from mathutils import Vector

def _rgb(c):
    return [((int(c[k:k+2],16)/255+.055)/1.055)**2.4 for k in (0,2,4)]+[1]

def _mat(label,c,rough=.74,scale=0,relief=.03,metal=0,fuzz=0):
    name='Trail • '+label
    if name in bpy.data.materials:return bpy.data.materials[name]
    m=bpy.data.materials.new(name);m.use_nodes=True;m.diffuse_color=_rgb(c)
    n=m.node_tree.nodes;link=m.node_tree.links.new;p=n.get('Principled BSDF')
    p.inputs['Base Color'].default_value=_rgb(c)
    p.inputs['Roughness'].default_value=rough
    p.inputs['Metallic'].default_value=metal
    p.inputs['Sheen Weight'].default_value=fuzz
    if scale:
        def node(t,x,y):
            a=n.new('ShaderNode'+t);a.location=(x,y);return a
        tex=node('TexCoord',-1100,180)
        noise=node('TexNoise',-860,180)
        link(tex.outputs['Object'],noise.inputs['Vector'])
        noise.inputs['Scale'].default_value=scale
        noise.inputs['Detail'].default_value=2.6
        noise.inputs['Roughness'].default_value=.65
        ramp=node('ValToRGB',-600,240)
        for i,v in enumerate([.62,1.32]):
            e=ramp.color_ramp.elements[i];e.position=[.21,.79][i];e.color=[min(a*v,1) for a in _rgb(c)[:3]]+[1]
        link(noise.outputs['Fac'],ramp.inputs['Fac']);link(ramp.outputs[0],p.inputs['Base Color'])
        bump=node('Bump',-350,-90);bump.inputs['Distance'].default_value=relief
        bump.inputs['Strength'].default_value=.52
        link(noise.outputs['Fac'],bump.inputs['Height']);link(bump.outputs['Normal'],p.inputs['Normal'])
    return m

def _obj(name,data,m):
    o=bpy.data.objects.new(name,data);bpy.context.collection.objects.link(o);data.materials.append(m)
    return o

def _mesh(name,v,f,m,bevel=0,smooth=True):
    me=bpy.data.meshes.new(name);me.from_pydata(v,[],f);me.update()
    if smooth:me.polygons.foreach_set('use_smooth',[True]*len(f))
    o=_obj(name,me,m)
    if bevel:
        b=o.modifiers.new('Soft edges','BEVEL');b.width=bevel;b.segments=3;b.harden_normals=True
        o.modifiers.new('Weighted normals','WEIGHTED_NORMAL')
    return o

def _box(name,center,dims,m,r=.12,rot=(0,0,0)):
    u,v,w=[d/2 for d in dims]
    verts=[(x,y,z) for z in (-w,w) for x,y in ((-u,-v),(u,-v),(u,v),(-u,v))]
    faces=[(0,3,2,1),(4,5,6,7)]+[(i,(i+1)%4,(i+1)%4+4,i+4) for i in range(4)]
    o=_mesh(name,verts,faces,m,min(r,min(u,v,w)*.985));o.location=center;o.rotation_euler=rot
    return o

def _rings(name,rows,m,closed=True,bevel=0):
    n=len(rows[0]);v=[];f=[]
    for j,row in enumerate(rows):
        if j:
            for i in range(n):
                a,b=len(v)-n+i,len(v)-n+(i+1)%n
                f.append((a,b,b+n,a+n))
        v.extend(row)
    if closed:f+=[tuple(reversed(range(n))),tuple(range(len(v)-n,len(v)))]
    return _mesh(name,v,f,m,bevel)

def _smooth(pts,count=5):
    p=[Vector(a) for a in pts];out=[]
    for i in range(len(p)-1):
        a,b,c,d=p[max(0,i-1)],p[i],p[i+1],p[min(len(p)-1,i+2)]
        for j in range(count):
            t=j/count
            out.append(b+.5*t*((c-a)+t*((2*a-5*b+4*c-d)+t*(-a+3*b-3*c+d))))
    return out+[p[-1]]

def _path(name,pts,m,r=.09,dash=False,smooth=4):
    p=_smooth(pts,smooth) if smooth else list(map(Vector,pts))
    cu=bpy.data.curves.new(name,'CURVE');cu.dimensions='3D';cu.bevel_depth=r;cu.bevel_resolution=2;cu.use_fill_caps=True
    def line(q):
        sp=cu.splines.new('POLY');sp.points.add(len(q)-1)
        for v,w in zip(sp.points,q):v.co=(*w,1)
    if dash:
        step=.48;cursor=0
        for a,b in zip(p,p[1:]):
            length=(b-a).length
            while cursor<length:
                d=(b-a).normalized()
                line([a+d*cursor,a+d*(cursor+step*.57)])
                cursor+=step
            cursor-=length
    else:line(p)
    return _obj(name,cu,m)

def _sp(x,p):return copysign(abs(x)**p,x)

def _mix(t,rows):
    for a,b in zip(rows,rows[1:]):
        if t<=b[0]:
            return [x+(y-x)*max(0,(t-a[0])/(b[0]-a[0])) for x,y in zip(a[1:],b[1:])]
    return rows[-1][1:]

def boot(s):
    """Sculpted last. Each level holds front, heel, width radius and roundness."""
    sole=_mat('Carbon tread','332826',.68,5,.047)
    sole2=_mat('Vibram midsole','755040',.73,6,.037)
    rand=_mat('Toe rubber','473734',.68,7,.052)
    nubuck=_mat('Honey nubuck','B56D36',.77,7,.061,fuzz=.14)
    lining=_mat('Wool lining','CCAA86',.87,6,.09,fuzz=.22)
    collar=_mat('Mocha collar','633A28',.67,5,.04,fuzz=.13)
    brass=_mat('Antique brass','A3774D',.39,0,metal=.64)
    thread=_mat('Saddle stitch','E6AC6D')
    welt=_mat('Welt','8D4925',.7,6)
    lace=_mat('Laces','AD5C28',.66,8,.05)
    last=[(0,-15.63,5.7,6.15,.72),(.83,-15.92,5.99,6.42,.72),
        (1.97,-15.97,6,6.45,.72),(2.24,-16,6.02,6.47,.72),
        (2.48,-15.85,5.91,6.26,.72),(2.72,-15.90,5.97,6.31,.72),
        (3.26,-15.72,5.8,6.16,.72),(3.51,-15.48,5.61,5.92,.72),
        (3.58,-15.31,5.52,5.78,.73),(4.4,-15.22,5.43,5.68,.76),
        (5.1,-14.96,5.35,5.58,.77),(5.78,-14.44,5.29,5.38,.79),
        (6.21,-13.84,5.22,5.18,.8),(6.56,-13,5.17,5.02,.82),
        (6.89,-11.57,5.11,4.9,.83),(7.15,-10.12,5.06,4.84,.84),
        (7.86,-8.26,4.99,4.78,.85),(8.8,-6.93,4.98,4.77,.86),
        (10.16,-5.98,4.99,4.85,.91),(11.9,-5.52,5.07,4.96,.94),
        (13.65,-5.27,5.23,5.04,.96),(14,-5.28,5.35,5.15,.96),
        (14.55,-5.32,5.52,5.29,.96),(15.34,-5.27,5.47,5.25,.97),
        (16,-5.14,5.13,4.94,.97),(16.3,-4.68,4.58,4.53,.98),
        (16.41,-4.22,4.11,4.13,1),(16.25,-3.76,3.68,3.7,1)]
    def level(a,row,gap=0):
        z,y0,y1,w,p=row
        t=_sp(cos(a),p);y=(y0+y1)/2-(y1-y0)*.5*t
        low=min(1,max(0,(10-z)*.21))
        x=(w+gap)*_sp(sin(a),p)*(1+low*(.055*t-.165*exp(-((y+2.3)/3.05)**2)))
        zz=z+low*(1.08*exp(-((y+2.1)/2.6)**2)+.97*exp(-((y+16)/2.72)**2))*.95
        return Vector((8.6*s+x,y-gap*t,zz))
    def at(a,z,gap=0):return level(a,[z]+_mix(z,last[:-1]),gap)
    def shell(label,rows,m):
        _rings(label,[[level(i*2*pi/52,r) for i in range(52)] for r in rows],m,False)
    shell('Bridged outsole',last[1:5],sole);shell('Shock layer',last[4:9],sole2)
    shell('Nubuck • upper',last[8:23],nubuck);shell('Collar',last[22:27],collar)
    shell('Cuff • lining',last[26:]+[(15,-3.63,3.63,3.63,1)],lining)
    # Close the cavities, including the underside visible on high steps.
    _rings('Inner sole',[[level(i*2*pi/52,r) for i in range(52)] for r in (last[1],last[2])],sole)
    _rings('Under the tongue',[[level(i*2*pi/52,r) for i in range(52)] for r in (last[18],(14.7,-3.73,3.73,3.73,1))],collar)
    for j,y in enumerate([-14,-11.5,-9,-6.5,-4,-1.5,1,3.5]):
        w=[3.15,4.51,4.84,4.74,4.02,3.78,4.11,3.31][j]
        dz=.92*exp(-((y+2.1)/2.2)**2)+.65*exp(-((y+16)/2.5)**2)
        for k in (-1,1):
            _box('Grip • lug',(8.6*s+k*w,y,dz+.73),(2.92,1.86,1.50),sole,.27,(0,0,k*(.19 if j<4 else -.19)))
            _box('Grip • chevron',(8.6*s+k*1.4,y,dz+.79),(2.57,1.3,1.27),sole,.16,(0,0,k*(-.29 if j<4 else .29)))
    # A recessed centre rib connects the chevrons to the arch.
    for k in (-1,1):
        _box('Sole • toe rib',(8.6*s+k*1.37,-14.98,1.24),(2.31,1.62,1.46),sole,.26,(0,0,k*.22))
    _box('Sole • heel rib',(8.6*s,4.73,.82),(6.3,1.67,1.52),sole,.28)
    # Shaped bumper over the toe.
    v=[];f=[]
    for j in range(7):
        for i in range(25):
            t=i/12-1;z=1.99+j*(2.96-2.26*t**4)/6
            v.append(at(t*.78,z,.20))
            l=len(v)-1
            if j*i:f.append((l-26,l-25,l,l-1))
    o=_mesh('Toe shield',v,f,rand)
    o.modifiers.new('Rubber thickness','SOLIDIFY').thickness=.23
    b=o.modifiers.new('Round rim','BEVEL');b.width=.1;b.segments=3
    for z,ma,w in [(3.43,sole2,.094),(13.64,welt,.102)]:
        _path('Rim',[at(i*pi/32,z) for i in range(65)],ma,w,False,0)
    _box('Pull tab',(s*8.6,5.25,15.86),(1.51,.72,3.67),collar,.34,(-.13,0,0))
    _box('Pull loop • amber stripe',(s*8.6,5.64,15.97),(.39,.165,3.19),thread,.06,(-.13,0,0))
    for k in (-1,1):
        for points in [[(0,6.52),(.43,6.21),(.82,5.68),(1.18,5.66),(1.46,6.65),(1.8,7.3),(2.23,7.45)],[(1.95,3.53),(2.03,5.55),(2.32,8.4),(2.58,10.25),(3.14,10.69)],[(.405,6.39),(.58,6.96),(.73,7.49),(.9,8.03),(1.04,9.11),(.94,10.9),(.97,13.66),(.87,13.73),(.74,13.81),(.46,13.81)]]:
            _path('Raised seam',[at(k*a,z,.035) for a,z in points],welt,.085)
            _path('Waxed stitch',[at(k*a,z+.17,.088) for a,z in points],thread,.044,True,10)
        _path('Collar binding',[at(k*a,z,.055) for a,z in [(.8,13.66),(1.54,13.66),(1.88,13.71),(2.16,13.69),(2.52,13.68),(2.88,13.67),(3.14,13.66)]],welt,.056)
        _path('Collar seam',[at(k*a,13.34,.068) for a in [.82+i*.15 for i in range(16)]],thread,.038,True)
        _path('Backstay',[at(k*a,z,.18) for a,z in [(2.49,10.5),(2.58,11.92),(2.69,13.65),(2.73,14.53)]],welt,.13)
    # Tongue edges, cast eyelets, laced criss-crosses.
    g=[]
    for i,(az,z) in enumerate([(.365,7.12),(.404,7.82),(.44,9.23),(.48,11.16),(.504,13.45)]):
        pair=[]
        for k in (-1,1):
            c=at(k*az,z,.16);out=Vector((k*.38,-.925,0))
            tangent=Vector((.925,k*.38,0));up=Vector((0,0,1))
            if i<2:out=Vector((k*.39,-.5,.76)).normalized();up=out.cross(tangent).normalized()
            _path('Solid brass D',[c+out*.09+tangent*.528*sin(j*pi/10)+up*.536*cos(j*pi/10) for j in range(21)],brass,.136,False,0)
            pair.append(c+out*.21)
        g.append(pair)
    for k in (-1,1):
        _path('Tongue piping',[at(k*.342,z,.07) for z in (7,7.8,9.2,11.14,13.45,15.22,16.14)],welt,.1)
    for j in range(4):
        for k in range(2):
            a,b=g[j][k],g[j+1][1-k];p=a.lerp(b,.5)
            p.y=at(0,p.z).y-.32-k*.29;p.z+=.045
            _path('Braided lacing',[a,a.lerp(p,.5)+Vector((0,-.10,.04)),p,b.lerp(p,.5)+Vector((0,-.10,.04)),b],lace,.244)
    _path('First eyelet',[g[0][0],(s*8.6,-10.8,7.24),g[0][1]],lace,.239)
    for k in (-1,1):
        _path('Tie-in',[g[-1][int(k>0)],(s*8.6+k*1.35,-5.47,13.66),(s*8.6,-5.98,13.49)],lace,.23)
        knot=Vector((8.6*s,-5.78,13.58))
        _path('Loop',[knot+Vector((x*k,y,z)) for x,y,z in [(0,0,0),(1.6,-.35,.93),(3.43,.05,1.24),(3.61,-.21,.23),(2.51,-.48,-.32),(.04,-.45,-.11)]],lace,.237)
        pts=[knot+Vector((x*k,y,z)) for x,y,z in [(0,-.41,.23),(1.71,-1,.01),(2.74,-1.07,-1.18),(3.17,-1.18,-2.35+.31*k)]]
        _path('Lace tails',pts,lace,.207);_path('Aglet',[pts[-1],pts[-1]+Vector((.35*k,-.12,-.89))],collar,.21)
    _path('Knot',[knot+Vector((.28*cos(t*.5),.69*sin(t*.5)-.12,.63*cos(t*.5))) for t in range(14)],lace,.324,False,0)

def _band(name,pts,m,width,thick=.32,axis=(1,0,0)):
    """Rounded webbing with its broad axis held parallel around corners."""
    rows=[];a=Vector(axis).normalized();p=_smooth(pts)
    for i,c in enumerate(p):
        b=(p[min(i+1,len(p)-1)]-p[max(0,i-1)]).cross(a).normalized()
        rows.append([c+a*(width*.5*_sp(cos(j*pi/8),.31))+b*(thick*.5*_sp(sin(j*pi/8),.31)) for j in range(16)])
    return _rings(name,rows,m)

def _roll(mat,binding):
    # Continuous coiled foam cross section with a stitched, soft exterior lip.
    rows=[]
    # A rounded lip on either end exposes the successive layers.
    for j in range(176):
        t=j/175
        a=-pi/2-6.28*pi*(1-t)
        r=.65+3.55*t
        row=[]
        for x,scale,offset in [(-19.53,1,0),(-19.46,1,.29),(-19.27,1,.44),(-19,1,.52),
                (-10,1,.52),(-8.4,.974,.52),(-6.8,1,.52),(0,1.012,.52),
                (6.8,1,.52),(8.4,.974,.52),(10,1,.52),(19,1,.52),
                (19.27,1,.44),(19.46,1,.29),(19.53,1,0),(19.46,1,-.29),
                (19.27,1,-.44),(19,1,-.52),(10,1,-.52),(8.4,.974,-.52),(6.8,1,-.52),
                (0,1.012,-.52),(-6.8,1,-.52),(-8.4,.974,-.52),(-10,1,-.52),(-19,1,-.52),
                (-19.27,1,-.44),(-19.46,1,-.29)]:
            d=(r+offset)*scale
            row.append((x,17+cos(a)*d,86+sin(a)*d))
        rows.append(row[::-1])
    _rings('Bivouac • continuous spiral foam',rows,mat)
    _rings('Mat • rolled core',[[(x,17+.83*cos(i*pi/15),86+.83*sin(i*pi/15)) for i in range(30)] for x in (-19.35,19.35)],binding,True,.13)

def _panel(name,levels,m,p=.57,softness=.04):
    rings=[]
    for z,x,y,w,d in levels:
        row=[]
        for i in range(48):
            t=i*pi/24
            squish=1+softness*(.55*sin(t*3+z*.42)+.25*cos(t*5-z*.8)+.2*sin(t*9+z*.6))
            row.append((x+w*_sp(cos(t),p)*squish,y+d*_sp(sin(t),p)*squish,z))
        rings.append(row)
    ob=_rings(name,rings,m)
    sub=ob.modifiers.new('Plump cloth','SUBSURF');sub.levels=1;sub.render_levels=1
    return ob

def pack():
    nylon=_mat('Oxide • brushed ripstop','BC4B12',.74,7,.071,fuzz=.14)
    piping=_mat('Tangerine binding','DE611B',.75,8,.045,fuzz=.14)
    flap=_mat('Persimmon • lid','D85711',.81,6,.068,fuzz=.19)
    seam=_mat('Topstitch • rust','F68A40')
    lining=_mat('Ballistic mesh','392621',.84,4,.13)
    web=_mat('Coffee webbing','50362f',.75,11,.061,fuzz=.11)
    black=_mat('Quick release nylon','312625',.41,0)
    metal=_mat('Warm gunmetal','826452',.35,metal=.65)
    tab=_mat('Zipper pull leather','A85C2C',.63,6)
    mat=_mat('Moss • dimpled EVA','8C803C',.79,4,.146,fuzz=.14)
    binding=_mat('Mat rim','A2934B',.71)
    # Rolled top, body, padded frame and lower reinforcement.
    _panel('Haul • main shell',[(54,0,15.9,8,4.7),(54.23,0,15.9,10.5,5.55),(55.3,0,15.92,12.1,6.62),(57.7,0,16.1,12.45,6.99),(60,0,16.2,12.15,6.93),(64,0,16.2,12.5,7.15),(67.2,0,16.3,12.19,7.08),(69.9,0,16.2,12.52,7.26),(72,0,16.2,12.13,6.92),(74,0,16.2,12.24,7.09),(77,0,16.3,11.7,6.65),(79,0,16.2,11.67,6.83),(81,0,16,10.45,5.77),(82.4,0,16,8,5)],nylon,.51,.042)
    _panel('Load lifter • backrest',[(55,0,10.23,8,1),(55.3,0,10.26,11.42,1.33),(63,0,10.25,11.65,1.55),(74,0,10.2,11.56,1.63),(79,0,10.21,10.92,1.56),(81,0,10.3,9.8,1.03)],lining,.42,.01)
    for k in (-1,1):
        _path('Cushion bead',[(k*x,y,z) for x,y,z in [(9.33,9.07,55),(11.24,9.43,57.38),(11.57,9.45,64),(11.55,9.59,73),(10.86,9.64,78),(9.32,9.7,80)]],web,.31)
        _path('Main zipper',[(k*x,y,z) for x,y,z in [(10.74,11.96,55.4),(12.12,12,58),(12.37,12.64,66.74),(12.24,13.25,72.8),(11.76,13.57,77.9),(10.4,14,80.11)]],web,.39)
        _path('Main zipper • teeth',[(k*x,y,z) for x,y,z in [(11,11.96,55.4),(12.45,12,58),(12.71,12.64,66.74),(12.54,13.25,72.8),(12.09,13.57,77.9),(10.6,14,80.11)]],metal,.111)
        _band('Roll-over tail',[(k*8.12,22.33,61),(k*8.68,22.62,57.4),(k*9.53,22.84,54.8),(k*9.55,23.34,52.42)],web,2.09)
        _band('Side compression',[(k*10.9,9.1,75.33),(k*12.18,11.66,74.24),(k*12.7,16.09,73.71),(k*12.41,20.07,73.03),(k*11.25,22.33,72.25),(k*9.57,22.64,71.36),(k*8.58,22.7,70.74),(k*7,22.65,70.18)],web,1.92,.35,(0,0,1))
        _box('Compression clasp',(k*12.96,15.02,73.96),(.83,3.05,2.54),black,.26,(-.14,0,0))
        _box('Compression clasp • inset',(k*13.39,15.02,73.96),(.18,1.7,1.9),web,.07,(-.14,0,0))
        _box('Compression clasp • bar',(k*13.51,15.02,73.96),(.27,.36,2.4),metal,.1,(-.14,0,0))
        _panel('Side pouch',[(57,k*12.4,16.4,.81,2.75),(57.62,k*12.95,16.4,2.12,3.89),(59.42,k*12.96,16.4,2.72,4.56),(63.5,k*12.92,16.4,2.9,4.74),(66.1,k*12.9,16.4,2.63,4.61),(68.24,k*12.84,16.4,2.25,4.33),(69.42,k*12.58,16.4,1.84,3.83),(69.6,k*12.52,16.43,1.21,3.3)],flap,.49,.021)
        def side(gap,dz):
            return [(k*(x+gap),y,z+dz) for x,y,z in [(14.21,12.01,67.21),(15.07,12.9,67.14),(15.41,15.5,66.82),(15.35,18.94,66.48),(14.77,20.45,66.21),(13.75,20.93,66.08)]]
        _path('Pouch • zip trim',side(0,0),web,.365)
        _path('Pouch • zip tooth',side(.341,.02),metal,.082,True,12)
        _path('Pouch • welt',side(.01,.48),piping,.144)
        _path('Pouch • lower seam',side(.01,-.43),piping,.128)
        _box('Pouch • slider',(k*15.58,13.81,66.67),(.66,.92,1.17),metal,.21)
        _band('Pouch • leather puller',[(k*15.77,13.81,66.52),(k*16.22,13.81,65.71),(k*16.24,13.73,64.32),(k*16.48,13.74,63.73)],tab,.71,.29,(0,1,0))
        _box('Pouch • leather end',(k*16.4,13.74,63.72),(.59,1.06,.97),tab,.265)
        _path('Pouch • lid seam',[(k*x,y,z) for x,y,z in [(13.71,11.87,67.77),(15.22,13.51,67.67),(15.33,16.42,67.22),(15.23,18.66,67),(14.83,20.35,66.89)]],seam,.05,True,12)
        _path('Side wall bead',[(k*x,y,z) for x,y,z in [(12.61,19.97,57.3),(14.76,20.41,59.7),(14.84,20.65,64.31),(14.41,20.46,67.79),(12.43,20.14,69.11)]],piping,.18)
    # Stow pocket with curved binding.
    _panel('Front • bellows',[(56.71,0,22.08,6.95,1.47),(56.9,0,22.48,8.05,2.19),(58.72,0,22.82,9.31,2.92),(63,0,22.91,9.6,3.09),(68,0,22.9,9.22,3.2),(70.34,0,22.7,8.85,2.72),(71.4,0,22.57,7.75,2.17),(71.67,0,22.4,6.98,1.76)],flap,.51,.023)
    edge=[(-7.33,24.61,70.17),(-8.45,25.21,68.14),(-8.73,25.18,63.45),(-8.13,25.08,59.42),(-6.76,25.04,58.34),(0,25.57,58.01),(6.76,25.04,58.34),(8.13,25.08,59.42),(8.73,25.18,63.45),(8.45,25.21,68.14),(7.33,24.61,70.17)]
    edge[0]=(-7.33,24.43,69.73);edge[-1]=(7.33,24.43,69.73)
    _path('Bellows binding',edge,piping,.215)
    _path('Bellows stitch',[(x,y+.17,z+.02) for x,y,z in edge],seam,.044,True,10)
    for dz,ma,w in [(0,web,.32),(.38,piping,.21),(-.42,piping,.18)]:
        _path('Front compartment • zip',[(x,y,z+dz) for x,y,z in [(-8.55,24.68,67.25),(-6.3,25.71,67.06),(0,26.06,66.85),(6.3,25.71,67.06),(8.55,24.68,67.25)]],ma,w)
    _path('Zip teeth',[(x,y+.34,z) for x,y,z in [(-8.55,24.68,67.25),(-6.3,25.71,67.06),(0,26.06,66.85),(6.3,25.71,67.06),(8.55,24.68,67.25)]],metal,.082,True,7)
    _box('Front • slider',(6.01,26.11,66.74),(.96,.68,1.17),metal,.2)
    _band('Front • puller',[(6,26.17,66.5),(6,26.58,65.81),(6.3,26.47,63.4)],tab,.86,.31)
    _box('Front • reinforced end',(6.27,26.47,63.39),(1.17,.66,1.05),tab,.26)
    # Hood over the top. Arc drops gently towards the centre.
    _panel('Haul • rain flap',[(75,0,21.61,8.62,2.55),(75.48,0,21.21,10.54,3.15),(77.23,0,20.76,11.86,3.73),(79.15,0,17.22,12.58,7.2),(81,0,16.59,11.91,7.12),(82.7,0,16.38,10.36,6.44),(83,0,16.44,9,5.03)],flap,.46,.028)
    rim=[(-11.81,17.1,78.69),(-11.23,22.38,77.55),(-9.27,23.86,76.34),(-5.14,24.47,75.87),(0,24.55,75.53),(5.14,24.47,75.87),(9.27,23.86,76.34),(11.23,22.38,77.55),(11.81,17.1,78.69)]
    _path('Flap edge',rim,piping,.25)
    _path('Flap stitch',[(x,y+.13,z+.28) for x,y,z in rim],seam,.045,True,10)
    _band('Closing strap',[(0,23.82,76.42),(0,24.64,74.54),(0,25.59,71.42),(0,26.53,67.21),(0,26.22,63.75),(0,25.89,58.37),(0,24.63,56.76),(0,22.4,56.58)],web,2.86,.38)
    _box('Folded end',(0,25.75,58.36),(3.03,.64,1.86),web,.26,(.24,0,0))
    _box('Release buckle • anchor',(0,24.85,71.16),(3.02,1.83,3.74),web,.5,(.2,0,0))
    _box('Release buckle',(0,26.38,71.12),(3.67,1.36,4.65),black,.58,(.2,0,0))
    for t in (-1,1):
        _box('Release buckle • slot',(0,27.05-t*.34,71.12+1.68*t),(2.76,.19,.58),web,.083,(.2,0,0))
        _box('Release buckle • lever',(t*1.83,26.48,71.28),(.58,1.18,1.98),metal,.27,(.2,0,0))
    _box('Release buckle • tongue',(0,27.13,71.2),(1.76,.18,1.9),black,.08,(.2,0,0))
    _path('Reinforced bottom seam',[(x,y,z) for x,y,z in [(-10,21.15,56),(-8.5,22.25,55.94),(0,22.89,55.59),(8.5,22.25,55.94),(10,21.15,56)]],seam,.041,True,8)
    _roll(mat,binding)
    for k in (-1,1):
        x=k*8.4
        yz=[(10.21,78.47),(11.62,81.04),(12.81,83.42)]
        for i in range(16,-1,-1):
            a=i*pi/16
            r=4.90-(1.5*pi-a)*3.55/(6.28*pi)
            yz.append((17+r*cos(a),86+r*sin(a)))
        yz.extend([(22.23,84),(23.24,81.9),(24.14,79.78),(24.28,78.1),(24.27,76.97)])
        # Strap fans out toward the shoulder attachment on the wearer side.
        strap=[(x+k*4.64*min(1,max(0,(17-y)*.253)),y,z) for y,z in yz]
        strap[0]=(k*10.18,10.21,78.47)
        strap[1]=(k*12.16,11.62,81.04)
        _band('Compression • mat strap',strap,web,2.47,.4)
        _box('Load adjuster',(k*12.85,12.33,84.35),(3.11,.79,2.24),black,.31,(-.18,0,0))
        _box('Load adjuster • tail',(k*12.85,11.91,84.34),(2.2,.2,1.63),web,.08,(-.18,0,0))
        _box('Load adjuster • slide',(k*12.85,11.77,84.34),(3.06,.33,.4),metal,.14,(-.18,0,0))
        _box('Mat strap • bound end',(x,24.19,77.1),(2.54,.61,.68),web,.17)
        for direction in (-1,1):
            _path('Box stitch',[(x+direction*.87,24.541,77.27),(x-direction*.87,24.48,79.16)],tab,.035,True)
        _box('Mat strap • adjuster',(x,21.57,85.44),(3.43,1,3.16),black,.41,(.16,0,0))
        _box('Mat strap • return',(x,22.10,85.44),(2.41,.22,2.03),web,.1,(.16,0,0))
        _box('Mat strap • steel bar',(x,22.27,85.44),(3.27,.35,.47),metal,.15,(.16,0,0))
