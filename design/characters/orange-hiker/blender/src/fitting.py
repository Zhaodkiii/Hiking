"""Fitting layer built against the same joints and hands as the full outfit."""
from craft import *
def body():
    lathe('Study • torso', [(z,0,y,a,b) for z,y,a,b in [
        (53,0,9.2,6.5),(55,0,9.7,6.88),(59,0,9.53,7.15),(62,-.28,9.26,7.2),
        (65,-.3,9.17,7),(70,-.05,9.62,6.98),(73.8,-.2,10.37,7.25),
        (77,0,11.45,7.22),(79,.22,12.8,6.1),(81,.22,11.5,5.1),
        (82.4,.08,7.3,4.41),(83.75,0,4.65,3.95),(84.1,0,3.66,3.7)]],skin,56,2)
def arms(s):
    lathe('Study • arm',[(z,x*s,0,a,b) for z,x,a,b in [
        (52.7,17,2.01,2.1),(54,17,2.22,2.22),(56.8,16.52,2.25,2.36),(59.9,16.04,2.72,2.92),
        (62.43,15.44,2.95,3.12),(65,14.84,2.74,2.83),(66.7,14.58,2.82,2.92),(69,13.98,3,3.24),
        (73,12.86,3.18,3.58),(75.9,12.13,3.57,3.94),(78.7,11.18,3.92,4.02),
        (80.23,10.95,3.28,3.29),(81.57,10.24,2.04,2.54),(81.86,9.77,.8,1.19)]],skin,36,2)
def legs(s):
    lathe('Study • leg',[(z,s*x,y,a,b) for z,x,y,a,b in [
       (4.03,8.6,.18,2.69,2.95),(7,8.6,0,3.18,3.53),(10,8.53,.1,3.15,3.34),
       (13,8.43,.45,3.45,3.7),(18,8.15,.73,4.48,4.93),(21.5,7.97,.82,4.56,4.92),
       (25.3,7.71,.33,4.07,4.33),(27.33,7.61,-.16,3.91,4.34),(29.5,7.44,-.5,4.23,4.87),
       (32,7.28,-.23,4.43,5.09),(35.8,7.05,-.3,4.68,5.66),(39,6.78,0,4.94,5.89),
       (44,6.46,0,5.01,5.94),(46.8,6.21,0,4.87,6.06),(48.65,6,0,4.41,5.52)]],skin,40,2)
def feet(s):
    chain("Study • instep",[(s*8.6,y,z,a) for y,z,a in [(4.69,3.63,.27),(4.45,3.68,.65),
        (3.42,3.95,.94),(1,4.12,1.09),(-1.5,4.02,1.04),(-4.7,3.21,.92),
        (-7.1,2.73,.9),(-8.4,2.61,.91),(-10.72,2.31,.74),(-11.3,2.23,.27)]],(4.11,2.81),skin,32,2,(1,0,0),.8)
    ball("Study • ankle",(s*8.59,0,5.43),(3.39,3.96,3.95),skin, n=32)
    for j in range(5):
        x=8.6+[-3.05,-1.1,.62,2.18,3.45][j];r=[1.18,.94,.89,.79,.67][j]
        ball('Toe',(x*s,-11.63+.49*j,1.84-.094*j),(r,r+1.45,r*.89),skin,(.07,0,0),24)
def belt(nav):
    lathe('Study • athletic shorts',[(z,0,0,x,y) for z,x,y in [(44.8,8.12,4.35),(46.8,10.41,6.9),(49.7,11.2,7.58),(53,10.82,7.55),(56.8,10.24,7.47),(57.46,9.93,7.3)]],nav,60,2,None,.85)
    lathe("Elastic • navy",[(z,0,0,x,y) for z,x,y in [(54.79,10.58,7.42),(55,10.72,7.91),(57.51,10.33,7.77),(57.89,10.12,7.37),(57.9,9.4,6.92)]],nav,132,2,lambda t,z:(.058*sin(t*59),.04*cos(t*4)))
def hem(s,nav):
    lathe('Shorts • leg',[(z,x*s,0,a,b) for z,x,a,b in [
      (38.85,6.76,5.21,6.25),(39.21,6.76,5.59,6.62),(40,6.73,5.48,6.56),(43.15,6.42,5.66,6.85),(46.5,6,5.94,7.22),(48.8,5.63,6.03,7.18),(51.75,5.1,5.89,7),(53.94,5,5.14,6.88)]],nav,44,2,lambda t,z:(.06*sin(9*t+z*.7),.22*cos(t*2)))
    tor("Shorts • seam",(6.73*s,0,39.79),(5.47,6.55),.072,nav)
def fit(rig,create,groups):
    col='11   |   Fitting • navy'
    nav=paint('Midnight stretch','1c2a49',.77,0,10,.19)
    def torso(z):
        a=ease(54,63,z)
        return [('Spine',a),('Pelvis',1-a)]
    create(col,torso,body);create(col,'Pelvis',belt,nav)
    for s,id in [(1,'.L'),(-1,'.R')]:
        def arm(z):
            a=ease(61,70,z)
            return [('Arm'+id,a),('Forearm'+id,1-a)]
        def leg(z):
            a=ease(24,36,z);b=ease(46,55,z)
            return [('Thigh'+id,a-b),('Shin'+id,1-a),('Pelvis',b)]
        create(col,arm,arms,s);create(col,leg,legs,s)
        create(col,'Foot'+id,feet,s);create(col,leg,hem,s,nav)
    main=ctx.view_layer
    main.name='01   |   Expedition'
    main.layer_collection.children[col].exclude=True
    layer=scene.view_layers.new('02   |   Fitting')
    layer.use=False
    for c in layer.layer_collection.children:
        if c.name[:2] in ('03','04','05','06','08','09'):
            c.exclude=True
    # Pose is a separate editable action, preserving the selected reel.
    reel=rig.animation_data.action
    saved={b.name:b.matrix_basis.copy() for b in rig.pose.bones}
    a=bpy.data.actions.new("01  试衣 • A-pose");a.use_fake_user=True
    rig.animation_data.action=a
    for pb in rig.pose.bones:
        pb.matrix_basis=Matrix.Identity(4)
        s=1 if pb.name.endswith('.L') else -1
        if pb.name.startswith('Arm'):
            basis=pb.bone.matrix_local.to_quaternion()
            pb.rotation_quaternion=basis.inverted()@Quaternion((0,1,0),-s*.48)@basis
        if pb.name.startswith('Pole') or pb.name in ('Map','CameraProp'):pb.scale=(.00001,)*3
        for key in ('location','rotation_quaternion','scale'):
            pb.keyframe_insert(data_path=key,frame=1,group=pb.name)
    for k in ('Blink.L','Blink.R','ClosedSmile'):
        rig[k]=float(k=='ClosedSmile')
        rig.keyframe_insert(data_path='["%s"]'%k,frame=1,group='Expression')
    a.asset_mark()
    rig.animation_data.action=reel
    rig.animation_data.action_slot=reel.slots[0]
    for b in rig.pose.bones:b.matrix_basis=saved[b.name]
    scene.frame_set(1)
