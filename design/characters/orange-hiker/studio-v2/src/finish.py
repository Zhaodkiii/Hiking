"""Garment surface, irregular compression pleats and seamless hands."""
from craft import *
from fiber import strands
def hand(s,id,rig):
    # Unite the palm, thenar and five fingers in rest space. Soft weights at MCP joints.
    old=set(bpy.data.objects)
    palm(s)
    for j in range(4):finger(s,j)
    ctx.view_layer.update()
    dg=ctx.evaluated_depsgraph_get()
    bm=bmesh.new()
    for o in sorted(set(bpy.data.objects)-old,key=lambda o:o.name):
        ev=o.evaluated_get(dg);bm.from_mesh(ev.data)
        bpy.data.objects.remove(o,do_unlink=True)
    me=bpy.data.meshes.new("Hand • topology"+id);bm.to_mesh(me);bm.free()
    o=bpy.data.objects.new('Hand • soft grip'+id,me);scene.collection.objects.link(o)
    me.materials.append(skin)
    for ob in ctx.selected_objects:ob.select_set(False)
    ctx.view_layer.objects.active=o;o.select_set(True)
    me.remesh_voxel_size=.112;me.use_remesh_preserve_volume=True
    bpy.ops.object.voxel_remesh()
    me=o.data;me.polygons.foreach_set('use_smooth',[True]*len(me.polygons))
    sm=o.modifiers.new('Palm blend','SMOOTH');sm.factor=.68;sm.iterations=6
    vg=[o.vertex_groups.new(name=b+id) for b in ['Hand','Thumb']+['Finger%d'%i for i in range(4)]+['Tip%d'%i for i in range(4)]]
    for v in me.vertices:
        x,y,z=v.co;x*=s
        k=min(3,max(0,round((y+2.12)/1.42)))
        thumb=ease(16.52,15.36,x)*ease(-1.25,-2.21,y)*ease(51,48.5,z)
        d=ease(49.3,46.54,z)*(1-thumb)
        bend=ease(46.67,44.6,z+.78*(k==3))
        for j,w in [(0,1-d-thumb),(1,thumb),(2+k,d*(1-bend)),(6+k,d*bend)]:
            if w>.00001:vg[j].add([v.index],w,'REPLACE')
    o.modifiers.new('Grip','ARMATURE').object=rig
    o.select_set(False);ctx.view_layer.objects.active=rig

def garment(s,fabric):
    # Continuous folds with distinct tangent directions at the compression points
    for v in fabric.data.vertices:
        x,y,z=v.co;x*=s
        leg=fabric.active_material==coal
        if leg:
            mid=8.45-.09*(z-24); dx=x-mid
            front=ease(1,-5,y)
            fold=-.63*exp(-((z-44.3-.67*dx-.67*s)/1.48)**2)*front
            fold-=.66*exp(-((z-38+.48*dx+.51*s)/1.14)**2)*front
            fold+=.39*exp(-((z-40+.48*dx+.51*s)/1.56)**2)*front
            fold+=.48*exp(-((z-30.8+.08*dx)/2.64)**2)*front
            fold-=.77*exp(-((z-27.8+.39*dx+.3*s)/1.03)**2)
            fold+=.51*exp(-((z-26.4+.38*dx+.2*s)/1.07)**2)
            fold-=.45*exp(-((z-34.3-.52*dx+s)/1.08)**2)*ease(-3,5,y)
            fold+=.23*sin(4*atan2(y,dx)+.26*z)*ease(54,44,z)
        else:
            mid=17-.205*(z-54);dx=x-mid
            fold=-.58*exp(-((z-64.74+.61*y+.34*s)/1.05)**2)
            fold+=.44*exp(-((z-62.9+.53*y+.46*s)/1.12)**2)
            fold-=.59*exp(-((z-59.4-.62*dx-.37*s)/.89)**2)
            fold+=.33*exp(-((z-57.9-.64*dx-.27*s)/1.06)**2)
            fold-=.35*exp(-((z-69-.4*dx+.72*s)/.96)**2)
            fold+=.17*sin(5*atan2(y,dx)+.23*z)
        rad=max(.1,hypot(dx,y))
        v.co.x+=s*dx/rad*fold;v.co.y+=y/rad*fold
    fabric.data.update()

def nap(groups,rig):
    # Sample triangle barycentrics once. Sleeve fibers are skinned just like the sleeve.
    rng=np.random.default_rng(390)
    felt=paint('Sherpa • raised tips','ff7317',.91,0,0,.27)
    ctx.view_layer.update();dg=ctx.evaluated_depsgraph_get()
    for ob in list(groups["03   |   Fleece"].objects):
        if ob.type!='MESH' or ob.active_material!=orange:continue
        if not ob.modifiers.get("Soft silhouette"):continue
        ev=ob.evaluated_get(dg);me=ev.data;me.calc_loop_triangles()
        pos=np.empty(len(me.vertices)*3,'f');me.vertices.foreach_get("co",pos);pos=pos.reshape(-1,3)
        ind=np.empty(len(me.loop_triangles)*3,'i');me.loop_triangles.foreach_get("vertices",ind)
        a,b,c=pos[ind.reshape(-1,3)].transpose(1,0,2)
        normals=np.cross(b-a,c-a);weight=np.linalg.norm(normals,axis=1)
        normals/=np.maximum(weight[:,None],1e-6)
        n=int(weight.sum()*6.6)
        j=rng.choice(len(a),size=n,p=weight/weight.sum())
        x,y=rng.uniform(size=(2,n,1));y=np.sqrt(y)
        roots=a[j]*(1-y)+y*(x*b[j]+(1-x)*c[j])
        v=normals[j];tangent=np.cross(v,rng.normal(size=(n,3)))
        tangent/=np.maximum(np.linalg.norm(tangent,axis=1)[:,None],.001)
        length=rng.uniform(.066,.205,(n,1))
        tips=roots+v*length+tangent*rng.normal(.03,.074,(n,1))
        width=rng.uniform(.017,.044,(n,1))
        if ob.parent:
            mid=(roots+tips)*.5+tangent*.042
            o=strands('Nap • '+ob.name,felt,np.stack([roots-v*.035,mid,tips],axis=1),np.concatenate([width,width*.75,width*.11],axis=1))
            o.parent=rig;o.parent_type='BONE';o.parent_bone=ob.parent_bone;o.matrix_parent_inverse=ob.matrix_parent_inverse.copy()
        else:
            pts=np.stack([roots-v*.034+width*tangent,roots-v*.034-width*tangent,tips],axis=1).reshape(-1,3)
            o=mesh('Nap • sleeve',pts.tolist(),np.arange(3*n).reshape(-1,3).tolist(),felt,0,False)
            id='.L' if roots[:,0].mean()>0 else '.R'
            u=o.vertex_groups.new(name='Arm'+id);l=o.vertex_groups.new(name='Forearm'+id)
            bins=np.clip((roots[:,2]-61)/9,0,1)
            bins=np.round(64*bins*bins*(3-2*bins)).astype(int)
            for k in np.unique(bins):
                ii=(np.nonzero(bins==k)[0][:,None]*3+np.arange(3)).ravel().tolist()
                u.add(ii,k/64,'REPLACE');l.add(ii,1-k/64,'REPLACE')
            md=o.modifiers.new("Sleeve • deformation","ARMATURE");md.object=rig;md.use_deform_preserve_volume=True
        scene.collection.objects.unlink(o);groups["03   |   Fleece"].objects.link(o)
        o.hide_set(True)
