from inspect5 import *
import sys,math,os

import moderngl as gl
from PIL import Image
ctx=gl.create_standalone_context()
pg=ctx.program(vertex_shader="""#version 330
in vec3 pos,col,norm;
in float part;
uniform float yaw,phase,lift,jump,walking,wave,look,blink,cheer;
out vec3 c,n,p;
mat2 rot(float a){return mat2(cos(a),sin(a),-sin(a),cos(a));}
void main(){
 p=pos;n=norm;c=col;
 float step=sin(phase)*walking;
 if(part==1.){
 float s=sign(p.x);
 float cycle=fract(phase/6.2831853+(s<0.?.5:0.));
 float swing=clamp(2.*cycle-1.,0.,1.);
 float toe=sin(3.141593*swing);
 float w=1.-smoothstep(.18,.76,p.y);
 float reach=.245-.98*cycle+.98*smoothstep(0.,1.,swing);
 p.z+=walking*w*reach;
 p.y+=walking*w*.143*toe;
 float a=s*jump*.48+.13*walking*toe*sin(6.2831853*swing);
 p.y-=.74;p.yz=rot(a)*p.yz;p.y+=.74;
 n.yz=rot(a)*n.yz;
 }
 if(part==6. || (part==7. && p.x<0.)){
  float w=part==6.?1.:smoothstep(.04,.32,-p.x);
  p.z+=w*.135*step;
  p.y+=w*(.31*cheer+.08*max(step,0.));
  p.xy-=vec2(-.35,1.08);
  p.xy=rot(-.38*w*cheer)*p.xy+vec2(-.35,1.08);
 }
 if(part==8.)p.y=1.55+(p.y-1.55)*(1.-.86*blink);
 if(part==2.){p.y+=lift*.425;p.z+=lift*.055;}
 if(part==3.){p.y+=lift*.425*clamp((p.z+.06)*2.55,0.,1.);}
 if(part==4.||part==8.){p.xz=rot(-look)*p.xz;n.xz=rot(-look)*n.xz;float a=.034*sin(phase)+.07*jump+.10*cheer;p.y-=1.55;p.xy=rot(a)*p.xy;p.y+=1.55;n.xy=rot(a)*n.xy;}
 if(part==5.){float a=mix(.89+.09*sin(phase),-.035+.27*sin(phase*1.7),wave);p.xy-=vec2(-.32,1.2);p.xy=rot(a)*p.xy+vec2(-.32,1.2);n.xy=rot(a)*n.xy;}
 if(part!=1.){
 p.y+=.043*step*step-.025*walking*abs(cos(phase));
 p.x+=.026*step;
 p.y-=.75;p.yz=rot(.07*walking)*p.yz;p.y+=.75;
 }
 float r=yaw+.07*step;p.xz=rot(-r)*p.xz;n.xz=rot(-r)*n.xz;
 p.y-=1.;p.yz=rot(.15)*p.yz;n.yz=rot(.15)*n.yz;
 gl_Position=vec4(p.xy*vec2(1.14,.88),-p.z*.6,1.);
}""",fragment_shader="""#version 330
in vec3 c,n,p;out vec4 color;
void main(){vec3 N=normalize(n);
float a=max(dot(N,normalize(vec3(-.5,.8,.7))),0.);
float b=max(dot(N,normalize(vec3(.6,.55,-.52))),0.);
vec3 l=c*(vec3(.51,.5,.51)+a*vec3(.76,.73,.62)+b*.62)+vec3(.1,.08,.065)*pow(b,4.)+vec3(.11)*pow(max(0.,dot(N,normalize(vec3(-.35,.45,1)))),34.);
color=vec4(pow(l,vec3(.45455)),1.);}
""")
ctx.enable(gl.DEPTH_TEST)
def actor(i):
 rows=[];idx=[];offset=0
 for x in d['nodes'][[4,20,37,52][i]:[19,36,51,69][i]]:
  if 'mesh' not in x:continue
  name=x['name'].split('.')[0];part={'pole':6,'gripHands':7,'gripSleeves':7,'eyes':8,'boots':1,'camera':2,'holdHands':2,'map':2,'holdSleeves':3,'waveHands':5,'waveSleeves':5}.get(name,4 if 'translation'in x else 0)
  for m in d['meshes'][x['mesh']]['primitives']:
   at=m['attributes'];v=acc(at['POSITION']);rows.append(np.c_[v,acc(at['COLOR_0'])[:,:3],acc(at['NORMAL']),np.full(len(v),part)])
   idx.append(acc(m['indices']).astype('i')+offset);offset+=len(v)
 return ctx.vertex_array(pg,[(ctx.buffer(np.vstack(rows).astype('f').tobytes()),'3f 3f 3f 1f','pos','col','norm','part')],ctx.buffer(np.vstack(idx).astype('i').tobytes()))
models=[actor(i) for i in range(4)]
size=(600,780);fb=ctx.simple_framebuffer(size,components=4,samples=4);dst=ctx.simple_framebuffer(size,components=4);fb.use()
def render(i,yaw,phase,lift,jump,walking,wave=0.,look=0.,blink=0.,cheer=0.):
 for k in ['yaw','phase','lift','jump','walking','wave','look','blink','cheer']:pg[k].value=float(locals()[k])
 fb.clear(0,0,0,0);models[i].render();ctx.copy_framebuffer(dst,fb)
 return Image.frombytes('RGBA',size,dst.read(components=4)).transpose(Image.Transpose.FLIP_TOP_BOTTOM)
