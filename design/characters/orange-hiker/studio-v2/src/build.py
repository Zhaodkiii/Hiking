"""Blender 4.5 LTS. Run with ../run.sh. Coordinates in centimetres."""
import os, sys, importlib
from pathlib import Path
here=Path(__file__).resolve().parent
sys.path.insert(0,str(here))
sys.dont_write_bytecode=True
import bpy
bpy.ops.wm.read_factory_settings(use_empty=True)
from craft import *
import face, hair, gear, finish
args=sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else []
out=here.parent
scene.name='山行 • Orange'
scene.unit_settings.system='METRIC';scene.unit_settings.scale_length=.01
scene.render.fps=24
scene.render.engine='CYCLES';scene.cycles.samples=12
scene.cycles.use_denoising=True;scene.cycles.max_bounces=4;scene.cycles.diffuse_bounces=2
scene.render.film_transparent=True
scene.view_settings.view_transform='AgX';scene.view_settings.look='AgX - High Contrast'
scene.view_settings.exposure=-.34
scene.world=bpy.data.worlds.new('Skylight');scene.world.use_nodes=True
scene.world.node_tree.nodes['Background'].inputs[0].default_value=(.53,.57,.66,1)
scene.world.node_tree.nodes['Background'].inputs[1].default_value=.35
scene.render.resolution_percentage=100
scene.render.resolution_x=1280;scene.render.resolution_y=1600
scene.render.image_settings.file_format='PNG';scene.render.image_settings.color_mode='RGBA'
groups={}
def group(name):
    if name not in groups:
        c=bpy.data.collections.new(name);scene.collection.children.link(c);groups[name]=c
    return groups[name]
rigdata=bpy.data.armatures.new("Trail skeleton")
rig=bpy.data.objects.new('山行 • Action rig',rigdata);group("00   |   Animation").objects.link(rig)
ctx.view_layer.objects.active=rig;rig.select_set(True);rig.show_in_front=False
rigdata.display_type='STICK'
bpy.ops.object.mode_set(mode='EDIT')
def bone(n,a,b,parent=None):
    e=rigdata.edit_bones.new(n);e.head=a;e.tail=b
    if parent:e.parent=rigdata.edit_bones[parent]
bone('Root',(0,0,0),(0,10,0))
bone('Pelvis',(0,0,49),(0,0,53),'Root')
bone('Spine',(0,0,53),(0,0,81),'Pelvis')
bone('Head',(0,0,87),(0,0,106),'Spine')
bone('Pack',(0,10,63),(0,10,82),'Spine')
for s,id in [(1,'.L'),(-1,'.R')]:
    sh,el,wr=(11.34*s,0,77.7),(14.76*s,0,65.87),(17*s,0,53.5)
    hp,kn,an=(5.92*s,0,49),(7.45*s,0,29.6),(8.6*s,0,8)
    bone('Arm'+id,sh,el,'Spine');bone('Forearm'+id,el,wr,'Arm'+id)
    bone('Hand'+id,wr,(17*s,0,47.3),'Forearm'+id)
    for j in range(4):
        y=-2.12+j*1.42
        bone('Finger%d'%j+id,(17*s,y,48),(17*s,y,44),'Hand'+id)
        bone('Tip%d'%j+id,(17*s,y,45.6+.7*(j==3)),(16.3*s,y,43.7+.7*(j==3)),'Finger%d'%j+id)
    bone('Thumb'+id,(16*s,-2.1,50),(14*s,-3.3,46.7),'Hand'+id)
    bone('Thigh'+id,hp,kn,'Pelvis');bone('Shin'+id,kn,an,'Thigh'+id)
    bone('Foot'+id,an,(8.6*s,-12,8),'Shin'+id)
    bone('Pole'+id,(0,0,0),(0,0,7),'Root')
for b in ('CameraProp','Map'):bone(b,(0,0,0),(0,0,8),'Root')
bpy.ops.object.mode_set(mode='OBJECT')
ctx.view_layer.update()
def create(col,bn,fun,*args):
    old=set(bpy.data.objects);fun(*args)
    obs=set(bpy.data.objects)-old
    print("Built",col, len(obs), flush=True)
    for item in obs:
        for md in item.modifiers:
            if md.type=="SUBSURF":md.use_limit_surface=False
    ctx.view_layer.update()
    for o in sorted(obs,key=lambda o:o.name):
        for c in list(o.users_collection):c.objects.unlink(o)
        group(col).objects.link(o)
        if bn is None:continue
        if o.name.startswith(('Fleece • articulated','Trail • pant')):
            finish.garment(args[0],o)
        if callable(bn) and o.type=='MESH':
            vg={}
            for v in o.data.vertices:
                for k,w in bn(v.co.z):
                    if w<=0:continue
                    if k not in vg:vg[k]=o.vertex_groups.new(name=k)
                    vg[k].add([v.index],w,'REPLACE')
            mod=o.modifiers.new('肌肉 • skin','ARMATURE');mod.object=rig;mod.use_deform_preserve_volume=True
            o.modifiers.move(len(o.modifiers)-1,0)
        else:
            key=bn(38)[0][0] if callable(bn) else bn
            o.parent=rig;o.parent_type='BONE';o.parent_bone=key
            rest=rigdata.bones[key]
            o.matrix_parent_inverse=(rest.matrix_local @ Matrix.Translation((0,rest.length,0))).inverted()
    return obs
def neck():
    lathe("Neck",[(81,0,0,4.3,4.5),(85,0,0,3.42,3.64),(89,0,0,3.14,3.6),(94,0,0,4,4.5)],skin)
def frame():
    ball("Hips",(0,0,52.85),(11.51,7.75,5.26),coal)
create("01   |   Face",'Head',face.build,rig)
create("02   |   Curls",'Head',hair.build)
create("01   |   Face",'Spine',neck)
create("03   |   Fleece",'Spine',coat)
create("04   |   Harness",'Spine',harness)
create("05   |   Trek pants",'Pelvis',frame)
create("06   |   Backpack",'Pack',gear.pack)
for s,id in [(1,'.L'),(-1,'.R')]:
    def arm(z):
        a=ease(61,70,z)
        return [('Arm'+id,a),('Forearm'+id,1-a)]
    def leg(z):
        a=ease(24,36,z);b=ease(46,56,z)
        return [('Thigh'+id,a-b),('Shin'+id,1-a),('Pelvis',b)]
    create("03   |   Fleece",arm,sleeve,s)
    create("05   |   Trek pants",leg,trousers,s)
    create("07   |   Hands",None,finish.hand,s,id,rig)
    create("08   |   Hikers",'Foot'+id,gear.boot,s)
for b in ['Map','Pole.L','Pole.R','CameraProp']:create("09   |   Props",b,props,b)
# Add fine surface relief, keeping the low-density editable jacket cage.
pile=bpy.data.textures.new('Orange fleece • nap',type='CLOUDS')
pile.noise_scale=.26;pile.noise_depth=1
for ob in groups["03   |   Fleece"].objects:
    if ob.type=='MESH' and ob.active_material==orange:
        sub=next((m for m in ob.modifiers if m.type=='SUBSURF'),None)
        if sub:
            sub.render_levels=3
            md=ob.modifiers.new('Loft • short pile','DISPLACE');md.texture=pile;md.texture_coords='LOCAL'
            md.strength=.225;md.mid_level=.51;md.show_viewport=False
finish.nap(groups,rig)
def studio(name,typ,pos):
    data=bpy.data.cameras.new(name) if typ=='CAM' else bpy.data.lights.new(name,typ)
    o=bpy.data.objects.new(name,data);group("10   |   Studio").objects.link(o);o.location=pos
    return o
def aim(o,pos):
    o.rotation_euler=(V(pos)-o.location).to_track_quat('-Z','Y').to_euler()
def area(name,pos,energy,size,color,target=(0,0,71)):
    o=studio(name,'AREA',pos);o.data.shape='DISK';o.data.size=size;o.data.energy=energy;o.data.color=color;aim(o,target)
area("Window",(-107,-97,166),297000,129,(1,.84,.698))
area("Bounce",(114,-93,122),103000,148,(.74,.86,1))
area("Edge light",(-54,64,152),675000,54,(1,.68,.39))
area("Hair light",(58,60,155),337000,93,(1,.79,.57))
area("Warm reflector",(0,-107,35),34100,99,(1,.83,.69))
area("High canopy",(-12,-3,187),104000,88,(1,.94,.84),(0,0,105))
cam=scene.camera=studio("Portrait",'CAM',(0,-360,69))
cam.data.type='ORTHO';cam.data.clip_end=2000
def view(yaw=0,tilt=0,z=60,scale=134,x=0,y=0):
    t=V((x,y,z));a,b=radians(yaw),radians(tilt)
    cam.location=t+V((sin(a)*cos(b),-cos(a)*cos(b),sin(b)))*400
    cam.data.ortho_scale=scale;aim(cam,t)
view()
scene.render.filepath="//frames/Trail_"
if 'neutral' not in args:
    import motion
    motion.animate(rig,scene)
else:
    for b in ['CameraProp','Pole.L','Pole.R','Map']:
        rig.pose.bones[b].scale=(.00001,)*3
ctx.view_layer.update()
ctx.view_layer.objects.active=rig
for o in ctx.selected_objects:o.select_set(False)
for screen in bpy.data.screens:
    for area in screen.areas:
        if area.type=='VIEW_3D':
            sp=area.spaces.active;sp.clip_end=4000
            sp.overlay.show_overlays=False;sp.shading.color_type='MATERIAL';sp.shading.light='STUDIO'
            sp.region_3d.view_distance=180;sp.region_3d.view_location=(0,0,62)
            sp.region_3d.view_rotation=Euler((pi/2-.08,0,.29)).to_quaternion()
            sp.region_3d.view_perspective='ORTHO'
            if screen.name=='Layout':sp.region_3d.view_perspective='CAMERA'
if 'save' in args:
    from shots import cams
    if 'neutral' not in args:
        # Cut between portrait cameras with markers. No animated orbit between actions.
        maincam=cam
        for i,spec in enumerate(cams):
            mark=next(m for m in scene.timeline_markers if m.frame==25+48*i)
            cam=studio('Shot %02d  |  '%(10+i)+mark.name,'CAM',(0,-400,68))
            cam.data.type='ORTHO';cam.data.clip_end=2000
            view(*spec);mark.camera=cam
            if i==0:
                target=V((spec[4],spec[5],spec[2]))
                cam.location=target+(cam.location-target)*.445
                cam.data.type='PERSP';cam.data.lens=44.85
        cam=scene.camera=maincam
        next(m for m in scene.timeline_markers if m.frame==1).camera=cam
        scene.frame_set(1)
        import fitting
        fitting.fit(rig,create,groups)
        scene.sync_mode='FRAME_DROP'
        rig.select_set(True)
        scene.render.use_persistent_data=True
        scene.render.resolution_x=1280;scene.render.resolution_y=1600
        for name in ['README.md','使用说明.md']:
            path=out/name
            if path.exists():bpy.data.texts.load(str(path),internal=True)

    import showroom
    showroom.tune(scene)
    ctx.preferences.filepaths.save_version=0
    bpy.ops.wm.save_as_mainfile(filepath=str(out/'Orange.blend'),compress=True)
if 'test' in args:
    scene.render.resolution_x=760;scene.render.resolution_y=650
    scene.cycles.samples=5
    view(0,1,102,46);scene.render.filepath='/tmp/oj-head.png'
    bpy.ops.render.render(write_still=True)
    view(15,3,61,138);scene.render.resolution_x=580;scene.render.resolution_y=810
    scene.render.filepath='/tmp/oj-full.png'
    bpy.ops.render.render(write_still=True)
