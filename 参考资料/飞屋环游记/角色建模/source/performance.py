"""Add editable performance keys, then render the two facial closeups."""
from pathlib import Path
import bpy, json
from mathutils import Vector
here=Path(__file__).resolve().parent.parent
bpy.ops.wm.open_mainfile(filepath=str(here/'UpCast.blend'))
bpy.context.preferences.filepaths.save_version=0
sc=bpy.context.scene
sc.frame_start=1
sc.frame_end=168
sc.render.fps=24
tracks={
    'Smile':[(1,.55),(24,.03),(46,0),(68,.37),(89,1),(114,.71),(141,.14),(169,.55)],
    'Wonder':[(1,0),(22,.35),(34,.97),(49,.68),(63,0),(169,0)],
    'Blink':[(1,0),(12,0),(14,1),(15,.96),(18,0),(104,0),(106,1),(109,0),(169,0)]
}
for name,keys in json.loads((here/'source'/'gestures.json').read_text()).items():
    tracks[name]=[(1+round(t*168),value) for t,value in keys]
for i,name in enumerate(['Carl','Russell','Dug','Kevin']):
    head=bpy.data.objects['Head'+name]
    # Revolve around anatomical pivots; inverses leave the rest pose unchanged.
    anchor=Vector([(.063,-.21,1.2),(-.044,-.079,1.031),(0,-.086,.72),(0,-.216,2.037)][i])
    delta=head.location-anchor
    for child in head.children:child.location+=delta
    head.location=anchor
    lag=i*4
    for k,w in [(1,0),(20,0),(32,1),(49,.89),(66,0),(103,0),(119,-.68),(136,-.48),(150,0),(169,0)]:
        head.rotation_euler=(w*[.02,.035,-.04,.025][i],w*[.04,-.05,.118,.06][i],w*[.119,-.166,.181,.106][i])
        head.keyframe_insert(data_path='rotation_euler',frame=k+lag)
    for ob in list(head.children)+[o for o in head.parent.children if o.type=="MESH"]:
        if ob.name.endswith('.iris'):
            x=ob.location.x
            for k,w in [(1,0),(15,0),(18,1),(48,1),(52,0),(97,0),(101,-1),(134,-1),(140,0),(169,0)]:
                ob.location.x=x+w*[.008,-.008,.01,0][i]
                ob.keyframe_insert(data_path='location',index=0,frame=k+lag)
        if not ob.data.shape_keys:continue
        for sk in list(ob.data.shape_keys.key_blocks)[1:]:
            for k,w in tracks[sk.name]:
                sk.value=w
                sk.keyframe_insert(data_path='value',frame=k+lag)
for frame,label in [(1,'At rest'),(14,'Blink'),(34,'Wonder'),(89,'Smile'),(119,'Glance'),(43,'Grip'),(60,'Wave in'),(73,'Wave out')]:
    sc.timeline_markers.new(label,frame=frame)
sc.frame_set(79)
sc.render.filepath='//飞屋小队.png'
bpy.ops.wm.save_as_mainfile(filepath=str(here/'UpCast.blend'),compress=True)
camera=sc.camera
sc.render.resolution_x=1280
sc.render.resolution_y=1100
sc.cycles.samples=14
sc.cycles.max_bounces=4
for name,title,x,h,frame in [('Russell','小罗',.67,1.274,82),('Carl','卡尔',-.64,1.477,81)]:
    for ob in sc.objects:
        if ob.type=='MESH' and ob.parent:ob.hide_render=not ob.name.startswith(name+'.')
    sc.frame_set(frame)
    camera.data.ortho_scale=1.334
    camera.location=(x,-7,h+.19)
    camera.rotation_euler=(Vector((x,0,h))-camera.location).to_track_quat('-Z','Y').to_euler()
    sc.render.filepath=str(here/(title+'特写.png'))
    bpy.ops.render.render(write_still=True)

dest=here
exec((here/'source'/'macro.py').read_text())
