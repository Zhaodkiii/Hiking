"""Check the saved master in a fresh process. Use Blender -b Orange.blend -P src/audit.py"""
import bpy, math
s=bpy.context.scene
rig=next(o for o in s.objects if o.type=='ARMATURE')
assert s.render.fps==24 and s.frame_end==456
assert len(s.timeline_markers)==10 and len(s.view_layers)==2
assert rig.animation_data.action.name.startswith('00')
assert len(bpy.data.actions)==11
assert all(i.packed_file or i.source in {'GENERATED','VIEWER'} for i in bpy.data.images)
assert any(i.packed_file for i in bpy.data.images)
assert all(m.use_nodes for m in bpy.data.materials if m.name.startswith('Portrait'))
print(len(rig.data.bones),'bones,',len(bpy.data.meshes),'meshes,',len(bpy.data.materials),'materials')
def prop(k):
    return {3:{'Pole.L','Pole.R'},4:{'Pole.L','Pole.R'},5:{'Map'},6:{'CameraProp'}}.get(k,set())
for k in range(9):
    start=25+48*k
    samples=[]
    for i in [0,10,24,36,47]:
        s.frame_set(start+i)
        assert s.camera.name.startswith('Shot %02d'%(k+10))
        pb=rig.pose.bones
        assert {n for n in ['Pole.L','Pole.R','Map','CameraProp'] if pb[n].scale.x>.5}==prop(k)
        vals=[f for n in ['Root','Head','Foot.L','Hand.R'] for row in pb[n].matrix for f in row]
        assert all(math.isfinite(x) for x in vals)
        samples.append(vals)
        shape=bpy.data.objects['01 · Face sculpt'].data.shape_keys
        for name in ['Blink.L','Blink.R','ClosedSmile']:
            assert abs(shape.key_blocks[name].value-rig[name])<.001
    assert any(abs(x-y)>.01 for x,y in zip(samples[0],samples[1]))
    print('PASS',s.camera.name)
for action in bpy.data.actions:
    if action.name.startswith(('00','01')):continue
    assert action.use_fake_user and action.frame_range[:]==(1,49)
    for fc in action.fcurves:
        assert abs(abs(fc.evaluate(1))-abs(fc.evaluate(49)))<.0001,(action.name,fc.data_path)
s.frame_set(1)
print('Ready')
