import bpy as b,sys,random,os
from mathutils import Vector as V,Matrix
from math import *
from pathlib import Path
P=Path(__file__).parent
sys.path.insert(0,str(P/'../../characters/orange-hiker/blender/src'))
import motion
s=b.context.scene
s.timeline_markers.clear()
rig=next(o for o in b.data.objects if o.type=='ARMATURE')
rig.animation_data_clear()
for c in b.data.collections:
 if c.name[:2] in ['09','10','04']:c.hide_render=True;c.hide_viewport=True
random.seed(21)
rand=random.uniform
def material(name,color,glow=0):
 m=b.data.materials.new(name);m.use_nodes=True
 n=m.node_tree.nodes.get('Principled BSDF')
 n.inputs[0].default_value=(*color,1)
 if glow:
  n.inputs['Emission Color'].default_value=(*color,1);n.inputs['Emission Strength'].default_value=glow
 return m
def box(p,d,m,r=0):
 b.ops.mesh.primitive_cube_add(size=1,location=p)
 o=b.context.object
 o.data.transform(Matrix.Diagonal((*d,1)));o.data.materials.append(m)
 if r:
  v=o.modifiers.new('Soft','BEVEL');v.width=r;v.segments=3
 return o
def light(p,col,e,r,target=None):
 data=b.data.lights.new('Glow','AREA' if target else 'POINT');o=b.data.objects.new('Light',data);s.collection.objects.link(o);o.location=p;data.energy=e;data.color=col
 if target:data.size=r;aim(o,target)
 else:data.shadow_soft_size=r
def aim(o,t):o.rotation_euler=(V(t)-o.location).to_track_quat('-Z','Y').to_euler()
wood=material('Walnut',(.15,.054,.028));trim=material('Edge',(.38,.18,.074));blue=material('Velvet',(.05,.086,.13));dark=material('Frame',(.024,.018,.025));cream=material('Porcelain',(.81,.63,.46));brass=material('Brass',(.51,.28,.08))
box((0,25,-7),(105,76,9),wood,1)
box((0,25,-1),(94,76,5),blue,2)
box((46,35,94),(5,4,200),wood,.5)
box((46,-20,102),(5,180,4),wood,.4)
for y in [65,-76]:
 box((46,y,94),(6,6,200),dark,.6)
box((46,0,6),(10,180,12),wood,1)
box((0,-76,6),(100,8,12),wood,1)
box((0,-76,12),(100,10,2),trim,.5)
box((43,0,12),(13,180,2),trim,.5)
box((0,70,86),(110,6,200),wood)
for z in [0,41,86,125,164]:
 box((15,54,z),(63,29,3),trim,.5)
 for j in range(11):
  h=rand(16,32)
  if z==41:continue
  x=-12+j*5
  box((x,54,z+1.5+h/2),(4.6,20,h),random.choice([wood,cream,blue,trim]),.3)
  box((x,43.9,z+h-3),(4.5,.3,.5),brass)
def cone(p,a,c,h,m):
 b.ops.mesh.primitive_cone_add(vertices=48,radius1=a,radius2=c,depth=h,location=p);o=b.context.object;o.data.materials.append(m);return o
cone((0,48,44),8,7,2,brass);cone((0,48,53),1,1,18,brass)
cone((0,48,67),13,7,16,material('Lamp',(1,.39,.082),5))
light((-6,38,58),(1,.42,.12),25000,6)
light((-63,-62,95),(1,.61,.39),109000,65,(0,0,35))
light((38,-52,85),(1,.49,.23),150000,40,(0,0,50))
light((30,20,115),(.36,.54,1),174000,50,(0,0,40))
cone((19,-74,18),4.5,5,10,cream);cone((19,-74,23.1),4.6,4.6,.2,dark)
b.ops.mesh.primitive_torus_add(major_radius=3,minor_radius=.8,location=(19,-79,18),rotation=(0,pi/2,0));b.context.object.data.materials.append(cream)
# detach pack at bind pose
rig.data.pose_position='REST';b.context.view_layer.update()
pack=list(next(c for c in b.data.collections if c.name.startswith('06')).objects)
bounds=[(o.matrix_world@V(v)).z for o in pack for v in o.bound_box]
for o in pack:
 mat=o.matrix_world.copy();o.parent=None;o.matrix_world=Matrix.Translation((-23,18,2-min(bounds)))@Matrix.Rotation(1.76,4,'Z')@Matrix.Translation((0,-19,0))@mat
rig.data.pose_position='POSE'
# panoramic backdrop
m=material('Alpenglow',(0,0,0));nt=m.node_tree
tex=nt.nodes.new('ShaderNodeTexImage');tex.image=b.data.images.load(str(P/'sky.png'));tex.image.pack();tex.extension='EXTEND'
em=nt.nodes.new('ShaderNodeEmission');em.inputs[1].default_value=1.85
nt.links.new(tex.outputs[0],em.inputs[0]);nt.links.new(em.outputs[0],nt.nodes['Material Output'].inputs[0])
def mesh(name,vs,fs,mat):
 me=b.data.meshes.new(name);me.from_pydata(vs,[],fs);o=b.data.objects.new(name,me);s.collection.objects.link(o);me.materials.append(mat);return o
vs=[]
for j in range(121):
 a=(j/120-.5)*2.5
 for z in [-5600,6900]:vs.append((10000*sin(a),-10000*cos(a),z))
sky=mesh('Summit',vs,[(i,i+2,i+3,i+1) for i in range(0,240,2)],m)
uv=sky.data.uv_layers.new()
for l in sky.data.loops:uv.data[l.index].uv=(l.vertex_index//2/120,l.vertex_index%2)
sky.visible_diffuse=False;sky.visible_shadow=False
# second vista through side window
sky2=sky.copy();s.collection.objects.link(sky2);sky2.rotation_euler.z=1.57;sky2.scale=(1.1,)*3;sky2.rotation_euler.z=1.74
for j in range(60):
 a=rand(-.9,2.3);d=rand(550,2600);h=rand(-.24,.025)*d
 x=d*sin(a);y=-d*cos(a)
 wall=material('Dusk',(.02,.032,.072),rand(.38,1.6))
 box((x,y,h-550),(163,155,1100),wall)
 box((x,y,h),(169,161,5),wall)
 box((x,y,h+9),(70,66,18),wall)
 for k in range(2):
  vs=[];fs=[]
  for row in range(10):
   for col in range(7):
    if random.random()>.18:continue
    u=col*22-68;z=h-26-row*30;i=len(vs)
    for w,v in [(0,0),(11,0),(11,15),(0,15)]:vs.append((x-82,y+u+w,z+v) if k else (x+u+w,y+78,z+v))
    fs.append(tuple(range(i,i+4)))
  win=mesh('Lights',vs,fs,material('Window',random.choice([(1,.46,.14),(1,.68,.33),(.34,.53,1)]),rand(1,5)))
  if j%3==0:
   f=random.randint(2,120);win.hide_render=True;win.keyframe_insert('hide_render',frame=f);win.hide_render=False;win.keyframe_insert('hide_render',frame=f+1)
for j in range(3):
 bird=mesh('Swift',[(0,-5,0),(-2,0,1),(-13,5,3),(0,3,0),(13,5,3),(2,0,1),(-2,9,0),(2,9,0)],[(0,1,2,3),(0,3,4,5),(1,3,6),(3,5,7)],dark)
 for f in range(113,151):
  bird.location=(-395+(f-122)*23-52*j,-1800,490+26*j+sin(f*.26)*9)
  bird.scale.z=1.25*sin(f*.85+j)+.3
  bird.keyframe_insert('location',frame=f);bird.keyframe_insert('scale',frame=f)

cam=b.data.objects.new('Window seat',b.data.cameras.new('Window seat'));s.collection.objects.link(cam);s.camera=cam;cam.data.clip_end=30000
cam.data.dof.use_dof=True
s.frame_start=1;s.frame_end=150;s.render.fps=15
def smooth(x):x=max(0,min(1,x));return x*x*(3-2*x)
for f in range(1,151):
 t=(f-1)/15
 motion.pose(rig,7,t/4)
 q=smooth((t-4.1)/1.7)
 pb=rig.pose.bones['Head'];sp=rig.pose.bones['Spine']
 def worldrot(bone):
  a=bone.bone.matrix_local.to_quaternion();return a@bone.rotation_quaternion@a.inverted()
 a=pb.bone.matrix_local.to_quaternion()
 pb.rotation_quaternion=a.inverted()@worldrot(sp).inverted()@motion.R(12-29*q+sin(2*t),-3,-14+15*q)@a
 for ob in rig.pose.bones:
  ob.keyframe_insert('rotation_quaternion',frame=f)
  if ob.name=='Root':ob.keyframe_insert('location',frame=f)
 for side in 'LR':
  key='Blink.'+side;rig[key]=max(0,1-min(abs(f-i) for i in [22,63,91])/2);rig.keyframe_insert('["'+key+'"]',frame=f)
 if f<=30:p=(-172+t*12,-60,61);target=(0,-1,46);lens=38;ap=1.4
 elif f<=48:p=(-89,-40+6*(t-2),34);target=(-23,15,19);lens=41;ap=.85
 elif f<=74:p=(-100+7*(t-3),-52,51);target=(0,-9,43);lens=48;ap=.8
 elif f<=97:p=(-68,-49+5*(t-5),52);target=(0,-10,59+3*(t-5));lens=53;ap=.55
 elif f<=122:p=(-22-7*(t-6.5),40-16*(t-6.5),65);target=(-14-10*(t-6.5),-60,72);lens=38;ap=.55
 else:p=(-20,-90-(t-8)*135,70+(t-8)*18);target=(0,-10000,1100);lens=39+7*(t-8);ap=3
 cam.location=p;aim(cam,target);cam.data.lens=lens;cam.data.dof.aperture_fstop=ap;cam.data.dof.focus_distance=(V(p)-V(target)).length if f<98 else 1/((1-smooth((f-98)/19))/55+1/9500)
 for ob,k in [(cam,'location'),(cam,'rotation_euler'),(cam.data,'lens'),(cam.data.dof,'aperture_fstop'),(cam.data.dof,'focus_distance')]:ob.keyframe_insert(k,frame=f)
s.render.film_transparent=False;s.render.use_persistent_data=True
s.cycles.max_bounces=2;s.cycles.samples=4;s.cycles.use_denoising=True
s.render.resolution_x=540;s.render.resolution_y=960;s.render.resolution_percentage=100
prefs=b.context.preferences.addons['cycles'].preferences;prefs.compute_device_type='METAL'
for dev in prefs.get_devices_for_type('METAL'):dev.use=dev.type=='METAL'
s.cycles.device='GPU';s.frame_set(1)
if 'film' in sys.argv:b.ops.wm.save_as_mainfile(filepath=str(P/'Window.blend'))
else:s.render.resolution_percentage=50;s.cycles.samples=2
for f in (range(1,151) if 'film' in sys.argv else [1,38,55,86,102,118,140]):
 s.frame_set(f);s.render.filepath=str(P/'frames'/('%03d.png'%f));b.ops.render.render(write_still=True)
