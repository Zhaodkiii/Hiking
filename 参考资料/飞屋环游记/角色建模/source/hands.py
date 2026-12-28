"""Join finger pads to the palm in a signed volume before adding surface details."""
def unify(c, cell=.0026, budget=5400):
    geo=bpy.data.meshes.new("Sculpt")
    geo.from_pydata(points,[],faces)
    geo.update()
    ob=bpy.data.objects.new("Temporary",geo)
    bpy.context.collection.objects.link(ob)
    bpy.context.view_layer.objects.active=ob
    ob.select_set(True)
    geo.remesh_voxel_size=cell
    geo.use_remesh_preserve_volume=True
    bpy.ops.object.voxel_remesh()
    soft=ob.modifiers.new('Blend','SMOOTH')
    soft.factor=.64
    soft.iterations=6
    bpy.ops.object.modifier_apply(modifier=soft.name)
    dec=ob.modifiers.new('Retopology','DECIMATE')
    dec.ratio=min(1,budget/(len(ob.data.polygons)*2))
    bpy.ops.object.modifier_apply(modifier=dec.name)
    data=ob.data
    points[:]=[v.co[:] for v in data.vertices]
    faces[:]=[f.vertices[:] for f in data.polygons]
    colors[:]=[bytes.fromhex(c)]*len(points)
    bpy.data.objects.remove(ob,do_unlink=True)
    bpy.data.meshes.remove(data)

def finger(path,c):
    sweep(path,c,14,4,.96)
    ball(path[-1][:3],path[-1][-1],c,16)

def nail(x,h,z,r,angle,sign=1):
    oval(x,h,z,r*.66,r*.77,.0036,'f6b399',angle,.74,16)
    tuft([(x-.51*r,h+.47*r,z+sign*.002,.0004),(x,h+.58*r,z+sign*.0026,.0014),
          (x+.51*r,h+.47*r,z+sign*.002,.0003)],'ffe3c8',6,3)

def hand(x,y,z,c,side):
    who='Carl' if side<0 else 'Russell'
    group(who+'.restHand')
    if side>0:
        sweep([(.473,.807,.117,.092),(.492,.716,.133,.094),(.495,.596,.185,.069),(.496,.56,.191,.059)],c,28)
    oval(x,y+.012,z,.089,.088,.062,c,-side*.115,.87)
    oval(x-side*.047,y-.002,z+.018,.044,.07,.042,c,-side*.28)
    tips=[]
    for j in range(4):
        dx=side*(j-1.5)*.041
        r=[.022,.022,.02,.016][j]
        xx=x+dx
        h=y-[.131,.148,.136,.104][j]
        d=z+.015-.007*j
        finger([(x+dx*.79,y-.018,z,.028),(xx,y-.066,d+.003,r*1.12),
            (xx+dx*.12,h+.031,d-.005,r),(xx+dx*.135-.013*side,h,d-.024,r*.9)],c)
        tips.append((xx+dx*.13-.006*side,h+.011,d+.005,r,.16*side))
    finger([(x-side*.043,y+.015,z+.017,.037),(x-side*.079,y-.034,z+.04,.028),
        (x-side*.091,y-.064,z+.057,.024),(x-side*.079,y-.092,z+.06,.02)],c)
    unify(c,budget=6900)
    for t in tips:nail(*t)
    nail(x-side*.081,y-.086,z+.079,.019,-side*.29)


def greeting(c):
    group('Russell.waveHand')
    sweep([(-.495,.964,.103,.096),(-.61,1.021,.146,.085),(-.699,1.154,.198,.061),(-.716,1.2,.2,.053)],c,28)
    oval(-.727,1.209,.201,.087,.094,.046,c,.39,.83)
    oval(-.691,1.197,.218,.045,.066,.038,c,.081)
    for j,(tx,h,d,r) in enumerate([(-.893,1.292,.218,.0175),(-.849,1.349,.212,.0205),
                                         (-.783,1.377,.202,.021),(-.705,1.369,.215,.020)]):
        bx=-.801+j*.042
        by=1.229+j*.014
        finger([(bx*.42-.727*.58,by-.041,.205,.025),(bx,by,.205,r*1.18),
                (bx+(tx-bx)*.49,(by+h)*.5,d-.009,r*1.03),
                (tx+(bx-tx)*.196,h-.019,d-.004,r*.94),(tx,h,d+.007,r*.88)],c)
    finger([(-.706,1.164,.209,.034),(-.674,1.194,.223,.032),
            (-.639,1.203,.23,.028),(-.608,1.227,.236,.024),(-.591,1.246,.244,.022)],c)
    unify(c,.00225,9300)
    # Cast each shallow palm fold back onto the remeshed skin.
    from mathutils.bvhtree import BVHTree
    tree=BVHTree.FromPolygons(points,faces)
    def fold(path):
        line=[]
        for u,v,r in spline(path,4):
            p=tree.ray_cast(Vector((u,-.36,v)),Vector((0,1,0)))[0]
            if p:line.append((u,v,-p.y+.00015,r))
        if len(line)>2:sweep(line,'f3ab80',6,1,.52)
    fold([(-.794,1.229,.0002),(-.759,1.239,.001),(-.721,1.258,.001),(-.701,1.257,.0002)])
    fold([(-.727,1.162,.0001),(-.713,1.2,.0011),(-.696,1.219,.0009),(-.668,1.224,.0001)])
    for u,v in [(-.845,1.268),(-.807,1.303),(-.765,1.327),(-.708,1.332),(-.613,1.224)]:
        fold([(u-.011,v-.003,.0001),(u,v,.00095),(u+.012,v+.004,.0002)])


def caneGrip(c):
    group('Carl.caneHand')
    oval(.574,.809,.352,.099,.071,.084,c,.045,.87)
    oval(.525,.79,.373,.059,.065,.069,c,.2)
    for j in range(4):
        x=.506+j*.047
        a=[0,.007,.003,-.009][j]
        r=[.024,.025,.023,.02][j]
        finger([(x,.83,.379,.031),(x-.003,.843+a,.421,.029),
            (x+.003,.832+a,.466,r*1.086),(x+.004,.804+a,.484,r),
            (x+.002,.776+a,.479,r*.935),(x-.003,.757+a,.456,r*.884)],c)
    finger([(.51,.797,.358,.035),(.485,.762,.405,.03),(.491,.743,.44,.026),(.531,.74,.453,.023)],c)
    unify(c,.00225,6200)
    for j in range(4):
        x=.506+j*.047
        y=.804+[0,.007,.003,-.009][j]
        a=.484+[.024,.025,.023,.02][j]
        for k in range(2):
            tuft([(x-.008,y+.002+k*.005,a-.002,.0002),(x+.003,y+.001+k*.005,a-.0004,.001),
                  (x+.016,y+.002+k*.005,a-.004,.0002)],'cc8e7a',6,3)
    nail(.523,.74,.474,.019,-1.47)
    # Wedding band seated on the ring finger, tilted with the proximal phalanx.
    for h,r,col in [(0,.0056,'c28638'),(.005,.0014,'ffe394'),(-.005,.0014,'e9b359')]:
        sweep([(.6+.027*cos(a),.838+.022*sin(a)+h,.458+.021*sin(a)-h,r)
            for a in np.linspace(0,2*pi,40)],col,8,1)
