from base import *
from crew import ctx,gl,render
import math
rng=np.random.default_rng(53)
DIMS=(634,1380)
# relief in map space, not survey data
Y,X=np.mgrid[:1380,:634].astype('f')
water=cv2.resize(m.astype('f'),DIMS)
land=cv2.GaussianBlur((water[:,:,2]-water[:,:,0]<54).astype('f'),(0,0),5)
h=np.zeros_like(X)
for s,amp in [(6,62),(12,26),(26,10),(70,3)]:
 h+=cv2.resize(rng.random((s*2,s),dtype='f'),DIMS,interpolation=cv2.INTER_CUBIC)*amp
h=cv2.GaussianBlur(land,(0,0),12)*(h-5)*.51
h=cv2.GaussianBlur(h,(0,0),6)
hy,hx=np.gradient(h)
bright=(1+.41*hx+.33*hy)/np.sqrt(1+.24*(hx*hx+hy*hy))
# spatial coordinate of each point along the app route
dist=np.zeros((2760,1268),np.float32)
for j in range(1,len(xy)):
 for k in range(6):
  u=length[j-1]+(length[j]-length[j-1])*k/6
  cv2.circle(dist,tuple(np.int32(2*pt(u))),10,float(u+.001),-1)
a=cv2.resize(np.clip(bright,.60,1.25),m.shape[1::-1])
rgb=m.astype('f')
tex=np.clip(rgb*a[...,None],0,255).astype('u1')
surf=ctx.texture(m.shape[1::-1],3,tex.tobytes());surf.build_mipmaps()
track=ctx.texture((1268,2760),1,dist.tobytes(),dtype='f4');track.filter=(gl.NEAREST,gl.NEAREST)
program=ctx.program(vertex_shader="""#version 330
in vec3 loc;
uniform vec2 center,sc;
uniform float zoom,tilt,spin,bend,factor;
out vec2 uv;out float fog;
void main(){
 uv=loc.xy/vec2(634.,1380.);
 vec2 q=loc.xy-center;
 q=mat2(cos(spin),sin(spin),-sin(spin),cos(spin))*q;
 float z=loc.z*factor+bend*(cos(loc.x*.024)*.45+1.);
 float v=(q.y*cos(tilt)-z*sin(tilt))*zoom;
 float depth=(q.y*sin(tilt)+z*cos(tilt))*zoom;
 float w=max(.22,1.-depth/3300.);
 gl_Position=vec4((vec2(q.x*zoom,v)+sc*w)*vec2(1./443.,-1./960.),-depth/4500.,w);
 fog=clamp((-v-210.)/980.,0.,.87);
}""",fragment_shader="""#version 330
in vec2 uv; in float fog;
uniform sampler2D colorTex,progress;
uniform float u,shadow;
out vec4 color;
void main(){
 vec2 p=abs(uv-.5)*vec2(634.,1380.)-vec2(291.,553.);
 if(length(max(p,vec2(0.)))>25.)discard;
 vec3 c=texture(colorTex,uv).rgb;
 float s=texture(progress,uv).r;
 if(s>0.&&s<u+.001)c=vec3(1.,.335,.095);
 c=mix(c,vec3(.97,1.,.95),fog*.79);
 if(shadow>0.)c=mix(vec3(.25,.55,.46),vec3(.67,.84,.71),shadow);
 color=vec4(c,1.);
}""")
xg=X[::3,::3];yg=Y[::3,::3]
vs=np.stack([xg,yg,h[::3,::3]],axis=2).astype('f')
cols=xg.shape[1];idx=np.arange(xg.size).reshape(xg.shape)[:-1,:-1].flatten()[:,None]+np.array([0,1,cols,1,cols+1,cols])
mesh=ctx.vertex_array(program,[(ctx.buffer(vs.tobytes()),'3f','loc')],ctx.buffer(idx.astype('i').tobytes()))
fb=ctx.simple_framebuffer((W,H),components=4)
def scene(center,scale,spin,tilt,sc,u,bend,factor):
 fb.use();ctx.enable(gl.DEPTH_TEST);fb.clear(0,0,0,0)
 surf.use(0);track.use(1)
 for k,v in dict(center=tuple(center),sc=tuple(sc),zoom=scale,spin=spin,tilt=tilt,u=u,colorTex=0,progress=1,bend=bend,factor=factor,shadow=0.).items():program[k].value=v
 for dy in [19,13,7,0]:
  program['shadow'].value=dy/21
  program['sc'].value=(sc[0],sc[1]+dy)
  if dy==0:ctx.enable(gl.DEPTH_TEST)
  else:ctx.disable(gl.DEPTH_TEST)
  mesh.render()
 im=I.frombytes('RGBA',(W,H),fb.read(components=4)).transpose(I.Transpose.FLIP_TOP_BOTTOM)
 def project(loc):
  x,y=loc;z=h[int(y),int(x)]*factor+bend*(math.cos(x*.024)*.45+1)
  x,y=loc-center;xx=x*math.cos(spin)-y*math.sin(spin);yy=x*math.sin(spin)+y*math.cos(spin)
  dep=(yy*math.sin(tilt)+z*math.cos(tilt))*scale
  return np.array([443,960])+sc+np.array([xx,yy*math.cos(tilt)-z*math.sin(tilt)])*scale/max(.22,1-dep/3300)
 return im,project
