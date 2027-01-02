"""Reopen the actual file so drivers, cuts and saved actions are tested."""
from pathlib import Path
import bpy,sys,os
s=bpy.context.scene
args=sys.argv[sys.argv.index('--')+1:]
d=Path(bpy.data.filepath).parent/'renders'
if 'metal' in args:
    prefs=bpy.context.preferences.addons['cycles'].preferences;prefs.compute_device_type='METAL'
    for dev in prefs.get_devices_for_type('METAL'):dev.use=dev.type=='METAL'
    s.cycles.device='GPU'
s.render.use_persistent_data=True
def shot(f,name,w,h,samples):
    s.frame_set(f)
    print('SHOT',f,s.camera.name,flush=True)
    s.render.resolution_x=w;s.render.resolution_y=h;s.cycles.samples=samples
    s.render.filepath=str(name)+'.png';bpy.ops.render.render(write_still=True)
if 'look' in args:
    for i in range(9):
        shot(25+48*i,'/tmp/testact'+str(i),400,500,4)
    shot(1,'/tmp/oturn',580,725,5)
if 'strip' in args:
    for i in range(9):
        for j in range(0,48,6):
            shot(25+48*i+j,'/tmp/opose%02d-%02d'%(i,j),200,250,2)
if 'still' in args:
    shot(1,d/'01',1440,1800,20)
    for i in range(9):shot(25+48*i,d/str(10+i),1280,1600,14)
if 'film' in args:
    temp=Path(os.environ['FRAME_DIR'])
    for i in range(216):
        shot(25+i*2,temp/('%04d'%i),576,720,4)
if 'views' in args or 'back' in args:
    neutral_camera=s.camera.matrix_world.copy()
    neutral_scale=s.camera.data.ortho_scale
    from math import cos,sin,radians
    from mathutils import Vector as V
    s.frame_set(1)
    for i,yaw in enumerate([90,180,-90,41,-41,139,-139,0],2):
        if 'back' in args and i not in (3,7,8):continue
        if i in (3,7,8):
            bpy.data.lights['Edge light'].energy=237000
            bpy.data.lights['Hair light'].energy=179000
        else:
            bpy.data.lights['Edge light'].energy=549000
            bpy.data.lights['Hair light'].energy=388000
        f=s.camera
        a=radians(yaw);b=radians(29 if i==9 else 2)
        target=V((0,3 if i!=9 else 0,60))
        f.location=target+V((sin(a)*cos(b),-cos(a)*cos(b),sin(b)))*400
        f.rotation_euler=(target-f.location).to_track_quat('-Z','Y').to_euler()
        f.data.ortho_scale=134 if i!=9 else 130
        shot(1,d/('%02d'%i),1080,1350,10)

    s.camera.matrix_world=neutral_camera
    s.camera.data.ortho_scale=neutral_scale
    bpy.data.lights['Edge light'].energy=549000
    bpy.data.lights['Hair light'].energy=388000
if 'fit' in args:
    rig=next(o for o in s.objects if o.type=='ARMATURE')
    rig.animation_data.action=bpy.data.actions["01  试衣 • A-pose"]
    for layer in s.view_layers:layer.use=layer.name.startswith('02')
    shot(1,d/'19',1080,1350,10)
