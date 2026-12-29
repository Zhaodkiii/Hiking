"""Export just the cast in the iOS debug viewer's native Y-up format."""
from pathlib import Path
import bpy, numpy as np, plistlib
out=Path(__file__).resolve().parent.parent
bpy.ops.wm.open_mainfile(filepath=str(out/'UpCast.blend'))
from mathutils import Vector
from mathutils.bvhtree import BVHTree
from math import cos,sin
# Local mesh coordinates already encode each character's neutral pose.
trees={}
for who in ['Carl','Russell','Kevin','Dug']:
    verts,faces=[],[]
    for ob in bpy.context.scene.objects:
        if ob.type!='MESH' or not ob.name.startswith(who+'.'):continue
        if ob.name.endswith(('.fleece','.iris')):continue
        offset=len(verts)
        verts.extend(v.co[:] for v in ob.data.vertices)
        faces.extend(tuple(offset+i for i in f.vertices) for f in ob.data.polygons)
    trees[who]=BVHTree.FromPolygons(verts,faces)
directions=[Vector((cos(k*2.4)*sin(np.arccos(k/11.5-1)),sin(k*2.4)*sin(np.arccos(k/11.5-1)),k/11.5-1)) for k in range(24)]
sun=Vector((-.68,-.42,.601)).normalized()
library={}
for ob in bpy.context.scene.objects:
    if ob.type!='MESH' or not ob.parent:continue
    geo=ob.data
    n=len(geo.vertices)
    x=np.empty((n,3),'f')
    normals=np.empty((n,3),'f')
    rgba=np.empty((n,4),'f')
    geo.vertices.foreach_get('co',x.ravel())
    geo.vertices.foreach_get('normal',normals.ravel())
    geo.color_attributes['Base'].data.foreach_get('color',rgba.ravel())
    who,channel=ob.name.split('.')
    tree=trees[who]
    visibility=np.ones(n)
    lit=np.ones(n)
    if channel not in ('iris','fleece','feathers','hair','eye'):
        for idx,(p,normal) in enumerate(zip(x,normals)):
            N=Vector(normal)
            origin=Vector(p)+N*.004
            total=0
            for ray in directions:
                w=ray.dot(N)
                if w<=0:continue
                dist=tree.ray_cast(origin,ray,.28)[3]
                if dist is not None:total+=w*(1-dist/.28)**2
            visibility[idx]=max(.43,1-.121*total)
            if N.dot(sun)>0 and tree.ray_cast(origin,sun,1.2)[0] is not None:lit[idx]=.24
    diffuse=np.maximum(0,normals@np.array(sun))
    edge=np.maximum(0,normals@np.array([.74,.54,.391]))**4
    sky=np.clip(normals[:,2],-.91,1)
    illum=(.71+.12*sky+.51*lit*diffuse)*visibility
    if channel=='iris':illum[:]=1.21
    if channel in ('suit','pack','cap'):
        illum*=1+.054*np.sin(190*x[:,2]+41*x[:,1])*np.cos(145*x[:,0])
    if channel in ('head','skin','nose','restHand','waveHand','caneHand') and who in ('Carl','Russell'):
        illum=.26+.76*illum
    rgba[:,:3]*=illum[:,None]
    rgba[:,:3]+=((edge*.18*visibility)[:,None]*np.array([1,.64,.32]))
    rgba[:,:3]=np.clip(rgba[:,:3],0,1)
    geo.calc_loop_triangles()
    tri=np.empty(len(geo.loop_triangles)*3,dtype='<u4')
    geo.loop_triangles.foreach_get('vertices',tri)
    def mobile(v):return (v[:,[0,2,1]]*[1,1,-1]).astype('<f4')
    vertices=np.column_stack((mobile(x),rgba)).astype('<f4')
    assert np.isfinite(vertices).all() and np.isfinite(normals).all() and tri.max()<n
    library[ob.name]=dict(vertices=vertices.tobytes(),normals=mobile(normals).tobytes(),triangles=tri.tobytes())
    if geo.shape_keys:
        for pose in list(geo.shape_keys.key_blocks)[1:]:
            deformed=np.empty_like(x)
            pose.data.foreach_get('co',deformed.ravel())
            assert np.isfinite(deformed).all() and np.max(abs(deformed-x)) < (.34 if pose.name.startswith("Wave") else .25)
            vertices[:,:3]=mobile(deformed)
            library['@'+ob.name+'.'+pose.name]=dict(vertices=vertices.tobytes(),normals=mobile(normals).tobytes(),triangles=tri.tobytes())
print('Expression channels:',sum(k.startswith('@') for k in library))
print([(k,sum(len(v['triangles'])//12 for key,v in library.items() if key.startswith(k))) for k in ('Carl','Dug','Russell','Kevin')])
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from articulate import articulate
articulate(library)
(out/'UpCast.meshdata').write_bytes(plistlib.dumps(library,fmt=plistlib.FMT_BINARY))
