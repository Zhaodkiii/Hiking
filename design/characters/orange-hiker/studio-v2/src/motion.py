"""Pose library. Analytic two-link solves are baked into ordinary editable FK keys."""
import bpy
from math import *
from mathutils import Vector as V, Matrix, Euler, Quaternion
def R(x=0,y=0,z=0):return Euler(tuple(map(radians,(x,y,z)))).to_quaternion()
def Rx(x):return R(x)
def Ry(x):return R(0,x)
def Rz(x):return R(0,0,x)
def align(src,dst):return V(src).rotation_difference(V(dst))
def elbow(a,b,c,dest,hint):
    p,q=V(b)-a,V(c)-b
    h=dest-a;length=min(h.length,p.length+q.length-.002)
    h.normalize()
    side=(V(hint)-h*h.dot(hint)).normalized()
    axial=(length**2+p.length_squared-q.length_squared)/(2*length)
    v=h*axial+side*sqrt(max(0,p.length_squared-axial**2))
    return align(p,v),align(q,h*length-v)
titles=['挥手 · Hello','行走 · Hike','跑步 · Run','上坡 · Ascent','下坡 · Descent','看地图 · Navigate','拍照 · Camera','休息 · Rest','登顶 · Summit']
span=48
def pose(rig,k,t):
    # World-space bone rotations relative to the bind pose
    bs=rig.pose.bones;rots={name:R() for name in bs.keys()}
    def B(n):return bs[n].bone.head_local.copy()
    ofs=V((0,0,0));props={}
    ph=2*pi*t;w=ph*(3 if k==2 else 2)+(pi if k in (1,2,4) else (-.29*pi if k==3 else 0))
    wave=cos(w);p=sin(ph);c=cos(ph);breathe=sin(ph-.4)
    spine=R();head=R();pack=R()
    if 0<=k<=4:
        lean=[3,5,12,10,-3][k]
        spine=R(lean+1.3*sin(2*w),2*sin(w),-7*wave)
        head=R(-3 if k in [0,3] else (7 if k==4 else 0),2*sin(w+.6),(12 if k==0 else 0)-2*wave)
        pack=R(3*cos(2*w-.5))@spine
        ofs.x=1.24*sin(w)
        ofs.z=-2.55-1.68*cos(2*w)
        if k==0:ofs.z=-3.3-1.4*cos(2*w)
        if k==2:ofs.z=1.5+4.1*cos(2*w)
        if k==3:ofs.z=-6-2.6*cos(2*w)
        if k==4:ofs.z=-5-2*cos(2*w)
    if k==5:
        spine=R(3+.6*breathe,0,1.2*p);head=R(19+1.7*breathe,2,8*c)
        props['Map']=(V((0,-23,76.4+.85*p)),R(-23+2*p,3*c,3*c))
    if k==6:
        up=(.5+.5*cos(ph))**.68
        spine=R(3,1,-3);head=R(4-5*up,-4,1)
        props['CameraProp']=(V((-3.75,-17.9,78+20.6*up)),R(-13+12*up,1.4*p,0))
    if k==7:
        ofs.z=-39.7
        spine=R(8+1.5*breathe,1.2*p,0);head=R(-7+1.8*breathe,-3,12*c)
    if k==8:
        # Short crouch, take-off, parabolic flight, catch, settle
        a=min(t,1-t);jump=max(0,1-(a/.17)**2)
        squat=exp(-((a-.217)/.056)**2)
        ofs.z=16*jump-7*squat
        spine=R(12*squat-4*jump,2*jump,0);head=R(-9*jump+6*squat,-4*jump,0)
    rots['Spine']=spine;rots['Head']=head;rots['Pack']=pack if 0<=k<=4 else spine
    for s,side in [(1,'.L'),(-1,'.R')]:
        hip,knee,ankle=[B(n+side) for n in ('Thigh','Shin','Foot')]
        sh,el,wr=[B(n+side) for n in ('Arm','Forearm','Hand')]
        shoulder=B('Spine')+spine@(sh-B('Spine'))
        arm,fore,hand=R(),R(),Ry(5*s)
        fingers=14;fan=0
        thigh,shin,foot=R(),R(),Rz(s*4)
        q=(w/(2*pi)+(.5 if s==1 else 0))%1
        if 0<=k<=4:
            stride=[17.5,14,16,14,14.8][k]
            swing=max(0,-sin(q*2*pi))
            dy=(4*q-1 if q<=.5 else cos((q-.5)*2*pi))*stride
            lift=[8,7,14,17,8][k]*swing
            if k==3:lift+=9.5*cos(q*2*pi)
            if k==4:lift+=-7*cos(q*2*pi)
            pitch=16*swing+5*sin(2*pi*q)
            if k==0:
                pitch-=24*max(0,cos(2*pi*q))**3;lift+=4.6*max(0,cos(2*pi*q))**4
            if k==2:
                thigh=Rx(-27-31*cos(2*pi*q)+7*sin(2*pi*q));shin=Rx(26-49*cos(2*pi*q)+30*swing-6*sin(2*pi*q))
                pitch=14-24*cos(2*pi*q)+27*swing-14*sin(2*pi*q)
            else:
                dest=ankle+V((-ofs.x,dy,lift-ofs.z))
                thigh,shin=elbow(hip,knee,ankle,dest,(s*.11,-1,0))
            foot=R(pitch,0,s*3)
            a=s*wave
            arm=R(-a*29+12,-s*5,0)
            fore=R(-a*32-18,-s*4,0);hand=fore;fingers=34
            if k==2:
                arm=R(-a*43+34,-s*9,0);fore=R(-a*35-56,-s*4,-s*12);hand=fore;fingers=69
            if k==0 and s==1:
                arm=Ry(-117-6*p)@Rx(-32)
                fore=Ry(-148+14*sin(3*ph))@Rx(-28)
                hand=Ry(31+23*sin(3*ph+.5))@Rx(30)@Rz(90)@Rx(180)
                fingers=3;fan=10
            if k in [3,4]:
                arm=R(-a*34+7,-s*14)
                fore=R(-a*27-77,-s*10)
                hand=Rx(-90)
                fingers=82
                joint=shoulder+arm@(el-sh)+fore@(wr-el)
                point=joint+hand@V((-s*2.36,0,-5.45))
                point+=V((0,0,1))
                rot=R(-a*13+1 if k==3 else -a*7-7,-s*4,0)
                props['Pole'+side]=(point,rot)
        if k in [5,6]:
            pos,rot=props['Map' if k==5 else 'CameraProp']
            hand=rot@R(-90,0,-s*13)
            delta=V((s*(10.65 if k==5 else 6.7),0,(-.25 if k==5 else 1 if s<0 else -2.55)))
            target=pos+rot@delta-hand@V((-s*1.77,0,-5.4))
            arm,fore=elbow(shoulder,el,wr,target,(s*.64,-.43,-1))
            fingers=55 if k==5 else 71
        if k==7:
            thigh=Rz(15*s)@Rx(-115)
            shin=Rz(14*s)@Rx(-35)
            foot=R(-23,0,14*s)
            arm=R(-61,-s*14,s*10)
            fore=R(-76,s*26,0)
            hand=R(-16,s*10,0);fingers=15
        if k==8:
            thigh=Ry(-s*jump*26)@Rx(-34*squat-(26+19*s)*jump)
            shin=Ry(-s*jump*19)@Rx(34*squat+(28-26*s)*jump)
            foot=R((19-s*16)*jump,-s*15*jump,s*8)
            reach=max(0,min(1,(.24-a)*7))
            arm=Ry(-s*(7+118*reach))@Rx(21*squat-10*jump)
            fore=Ry(-s*(7+133*reach))@Rx(8*squat-18*jump)
            hand=fore@Rz(90*s*reach);fan=9*reach;fingers=20*(1-reach)
        for key,rot in [('Thigh',thigh),('Shin',shin),('Foot',foot),('Arm',arm),('Forearm',fore),('Hand',hand)]:
            rots[key+side]=rot
        for j in range(4):
            rots['Finger%d'%j+side]=hand@Rx((j-1.5)*fan)@Ry(s*(fingers+j*1.4))
    bs['Root'].location=ofs
    for key in ('Map','CameraProp','Pole.L','Pole.R'):
        loc,rots[key]=props.get(key,(V((0,0,54)),R()))
        bs[key].scale=((1. if key in props else .00001),)*3
        bs[key].location=bs[key].bone.matrix_local.to_quaternion().inverted()@loc
    for pb in bs:
        basis=pb.bone.matrix_local.to_quaternion()
        par=rots[pb.parent.name] if pb.parent else R()
        q=basis.inverted()@par.inverted()@rots[pb.name]@basis
        if q.dot(pb.rotation_quaternion)<0:q.negate()
        pb.rotation_quaternion=q
    for key in ['Blink.L','Blink.R','ClosedSmile']:
        if key not in rig:continue
        v=max(0,1-abs(t-.75)*20)
        if key=='ClosedSmile':v=1.0 if k==5 else .1 if k in (2,7) else 0
        elif key=='Blink.L' and k==6:v=up**2
        rig[key]=float(v if k>=0 else 0)
def animate(rig,scene):
    rig.animation_data_create()
    actions=[]
    for k,title in enumerate(titles):
        act=bpy.data.actions.new('%02d  %s'%(10+k,title));act.use_fake_user=True
        rig.animation_data.action=act
        for i in range(0,span+1,2):
            t=i/span;pose(rig,k,t)
            for pb in rig.pose.bones:
                if pb.name.startswith('Pole') or pb.name in ('Map','CameraProp'):
                    pb.keyframe_insert(data_path='scale',frame=i+1,group=pb.name)
                    pb.keyframe_insert(data_path='location',frame=i+1,group=pb.name)
                if pb.name=='Root':pb.keyframe_insert(data_path='location',frame=i+1,group=pb.name)
                pb.keyframe_insert(data_path='rotation_quaternion',frame=i+1,group=pb.name)
            for key in ['Blink.L','Blink.R','ClosedSmile']:
                if key in rig:rig.keyframe_insert(data_path='["%s"]'%key,frame=i+1,group="Expression")
        act.asset_mark();actions.append(act)
    rig.animation_data.action=None
    # Keep a single, immediately playable overview action and independent clips.
    reel=bpy.data.actions.new('00   •   山行  /  全部动作');reel.use_fake_user=True
    rig.animation_data.action=reel
    pose(rig,-1,0)
    for pb in rig.pose.bones:
        pb.rotation_quaternion=R()
        if pb.name.startswith(('Hand','Foot','Forearm')):
            s=1 if pb.name.endswith('.L') else -1
            basis=pb.bone.matrix_local.to_quaternion()
            turn=(Rz(s*19)@Ry(8*s) if pb.name.startswith('Hand') else Rz(s*9) if pb.name.startswith('Foot') else Ry(-3*s))
            pb.rotation_quaternion=basis.inverted()@turn@basis

        if pb.name.startswith('Finger'):pb.rotation_quaternion=Ry(-19 if pb.name.endswith('.L') else 19)
    scene.timeline_markers.new('正面 • Studio',frame=1)
    for src in actions[0].fcurves:
        fc=reel.fcurves.new(src.data_path,index=src.array_index,action_group=src.group.name)
        v=rig.path_resolve(src.data_path)
        v=v[src.array_index] if not isinstance(v,(int,float)) else v
        if src.data_path.endswith('.scale'):v=.00001
        for f in (1,24):fc.keyframe_points.insert(f,v,options={'FAST'}).interpolation='CONSTANT'
    for k,act in enumerate(actions):
        scene.timeline_markers.new(titles[k],frame=25+span*k)
        for src,fc in zip(act.fcurves,reel.fcurves):
            assert fc.data_path==src.data_path and fc.array_index==src.array_index
            for kp in src.keyframe_points[:-1]:
                fc.keyframe_points.insert(24+k*span+kp.co.x,kp.co.y,options={'FAST'}).interpolation='LINEAR'
            end=fc.keyframe_points.insert(24+(k+1)*span,src.keyframe_points[-1].co.y,options={'FAST'})
            end.interpolation='CONSTANT';fc.update()
    rig.animation_data.action_slot=reel.slots[0]
    rig.update_tag()
    scene.frame_start=1;scene.frame_end=24+span*len(titles);scene.frame_set(1)
