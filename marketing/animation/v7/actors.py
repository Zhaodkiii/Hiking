"""Render the four shipped TrailLook presets from their iOS binary mesh library."""
from pathlib import Path
import plistlib
import moderngl as gl
import numpy as np
from PIL import Image

ROOT=Path(__file__).resolve().parents[3]
PLAZA=ROOT/'HikingApp/HikingAppClient/Features/Plaza'
PARTS=plistlib.loads((PLAZA/'TrailPlaza.meshdata').read_bytes())
ctx=gl.create_standalone_context()
size=(886,1920)
buffer=ctx.simple_framebuffer(size,components=4,samples=4)
resolve=ctx.simple_framebuffer(size,components=4)
shader=ctx.program(vertex_shader="""#version 330
in vec3 point,normal,base;
in float bone;
uniform vec4 targets;
uniform float locked;
uniform vec3 anchor;
uniform float unit,heading,phase,pace,raise,blink,look,lean,shadow,cam;
out vec3 c,n;
mat2 rot(float a){float s=sin(a),d=cos(a);return mat2(d,s,-s,d);}
void main(){
 vec3 p=point;n=normal;c=base;
 float a=phase;
 float sway=sin(a)*.032*pace;
 if(bone==1.||bone==2.){
  // Feet remain stationary relative to the ground over the stance half-cycle.
  float q=fract(a/6.2831853+(bone==2.?.5:0.));
  float r=clamp(q*2.-1.,0.,1.);
  float reach=(.275-1.10*q+1.10*r*r*(3.-2.*r))*pace;
  float w=1.-smoothstep(.16,.77,p.y);
  if(locked>0.){
   vec2 dest=bone==1.?targets.xy:targets.zw;
   w=1.-smoothstep(.21,.76,p.y);
   p.z+=(-dest.x-(bone==1.?.04238:.08224))*w;
   p.y-=dest.y*w;

  }else p.z+=reach*w;
  p.y+=w*.135*sin(3.141593*r)*pace;
  float bend=sin(r*6.283)*.19*pace*w*(1.-locked);
  p.yz=rot(bend)*p.yz;n.yz=rot(bend)*n.yz;
 }else{
  if(bone==3.)p+=vec3(0.,.423,.065)*raise;
  if(bone==4.){p.yz-=vec2(1.182,.012);p.yz=rot(-1.55*raise)*p.yz+vec2(1.182,.012);n.yz=rot(-1.55*raise)*n.yz;}
  if(bone==5.||bone==6.){
   if(bone==6.)p.y=1.552+(p.y-1.552)*(1.-.87*blink);
   p.y-=1.548;p.xz=rot(look)*p.xz;n.xz=rot(look)*n.xz;
   p.xy=rot(.038*sin(phase*.5))*p.xy;p.y+=1.548;
  }
  if(bone==7.)p.z+=sin(phase)*sign(p.x)*.17*pace*(1.-smoothstep(.79,1.25,p.y));
  p.y-=.77;p.yz=rot(lean)*p.yz;p.y+=.77+.044*pace*sin(a)*sin(a);
  p.x+=sway;
  p.y-=locked*.043*exp(-120.*pow(abs(fract(a/3.141593)-.11),2.));
 }
 p.xz=rot(-heading)*p.xz;n.xz=rot(-heading)*n.xz;
 if(shadow>0.){p.x+=.52*p.y;p.z-=.59*p.y;p.y=0.;}
 p.yz=rot(cam)*p.yz;n.yz=rot(cam)*n.yz;
 vec3 v=anchor+p*unit;
 gl_Position=vec4((v.xy-vec2(443.,960.))/vec2(443.,960.),-v.z/4000.,1.);
}""",fragment_shader="""#version 330
in vec3 n,c;
out vec4 frag;
void main(){
 vec3 N=normalize(n);
 float d=max(dot(N,normalize(vec3(-.55,.83,.58))),0.);
 float rim=pow(max(dot(N,normalize(vec3(.55,.64,-.6))),0.),2.);
 vec3 warm=vec3(1.,.89,.74)*d*1.03+vec3(.52,.53,.57)+rim*.48;
 vec3 l=warm*c+.19*pow(max(dot(N,normalize(vec3(-.38,.42,1.))),0.),36.)+vec3(.11,.079,.042)*rim;
 frag=vec4(pow(max(l,vec3(0)),vec3(.454545)),1.);
}""")
def tint(hexval):
 return (np.array(list(bytes.fromhex(hexval)))/255)**2.2
def build(i):
    coat=tint(['FF831A','F9D7A0','729542','268DE1'][i])
    skin=tint(['f5c7a8','ffeee3','e9c6aa','ffdac4'][i])
    rows=[];tri=[];offset=0
    def part(name,kind=0,color=None,fit=False):
        nonlocal offset
        key=name+str(i) if fit and name+str(i) in PARTS else name
        item=PARTS[key]
        data=np.frombuffer(item['vertices'],'<f4').reshape(-1,7)
        pos=data[:,:3].copy()
        if kind in (5,6):
            pos[:,1]-=1.548
            pos*=np.array([(1.06,.99,1.02),(.93,1.02,1),(.90,1.09,1.01),(1.09,1.04,1.06)])[i]
            pos[:,1]+=1.548
        n=np.frombuffer(item['normals'],'<f4').reshape(-1,3)
        c=data[:,3:6] if color is None else data[:,3:6]*color
        rows.append(np.c_[pos,n,c,np.full(len(n),kind)])
        tri.append(np.frombuffer(item['triangles'],'<u4')+offset)
        offset+=len(n)
    part('boots',1,fit=True);part('rightBoot',2,fit=True)
    part('body',fit=True);part('trim',fit=True);part('coat',0,coat,True)
    gear=['grip','hold','hold','bare'][i]
    k=[0,3,0,7][i]
    part(gear+'Hands',k,skin);part(gear+'Sleeves',k,coat)
    if i in (1,2):part('shoulders',4 if i==1 else 0,coat)
    if i!=3:part(['pole','camera','map'][i],k,fit=True)
    for name in ['face','eyes','pupils','smile','brows']:
        part(name,6 if name in ['eyes','pupils'] else 5,skin if name=='face' else None,True)
    part(['hair0','coveredhair1','coveredhair2','coveredhair2'][i],5)
    if i==1:part('hat',5)
    if i==2:part('spectacles',5)
    if i>=2:part('cap',5,coat);part('capBadge',5)
    return ctx.vertex_array(shader,[(ctx.buffer(np.vstack(rows).astype('f').tobytes()),'3f 3f 3f 1f','point','normal','base','bone')],ctx.buffer(np.concatenate(tri).astype('u4').tobytes()))
models=[build(i) for i in range(4)]
def draw(actors,shadow):
    buffer.use();ctx.enable(gl.DEPTH_TEST);buffer.clear()
    for i,x,y,z,unit,yaw,phase,pace,lift,blink,look,lean,cam,*extras in actors:
        shader['locked'].value=float(bool(extras))
        shader['targets'].value=tuple(extras[0]) if extras else (0,0,0,0)
        shader['anchor'].value=(x,1920-y,z)
        for key,v in zip(['unit','heading','phase','pace','raise','blink','look','lean','cam','shadow'],[unit,yaw,phase,pace,lift,blink,look,lean,cam,shadow]):
            shader[key].value=float(v)
        models[i].render()
    ctx.copy_framebuffer(resolve,buffer)
    return Image.frombytes('RGBA',size,resolve.read(components=4)).transpose(Image.Transpose.FLIP_TOP_BOTTOM)
