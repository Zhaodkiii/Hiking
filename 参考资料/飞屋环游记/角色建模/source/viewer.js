import gestures from './gestures.json'
import * as T from 'three'
import {GLTFLoader} from 'three/examples/jsm/loaders/GLTFLoader.js'
import {OrbitControls} from 'three/examples/jsm/controls/OrbitControls.js'
const $=q=>document.querySelector(q), canvas=$('canvas')
const scene=new T.Scene(),camera=new T.OrthographicCamera(-1,1,1,-1,.05,70)
const renderer=new T.WebGLRenderer({canvas,alpha:true,antialias:true})
renderer.setPixelRatio(Math.min(1.6,devicePixelRatio))
renderer.toneMapping=T.ACESFilmicToneMapping
renderer.toneMappingExposure=1.14
renderer.shadowMap.enabled=true
renderer.shadowMap.type=T.PCFSoftShadowMap
const orbit=new OrbitControls(camera,canvas)
orbit.enablePan=false
orbit.enableDamping=true
orbit.minPolarAngle=.42
orbit.maxPolarAngle=Math.PI*.51
orbit.minZoom=.66
orbit.maxZoom=4
orbit.autoRotateSpeed=2.3
orbit.enableDamping=!matchMedia('(prefers-reduced-motion: reduce)').matches
scene.add(new T.HemisphereLight(0xf9faff,0xffdac5,1.56))
function light(color,p,x,y,z,shadow=false){
 const l=new T.DirectionalLight(color,p)
 l.position.set(x,y,z)
 if(shadow){
  l.castShadow=true
  l.shadow.mapSize.set(1024,1024)
  Object.assign(l.shadow.camera,{left:-4,right:4,top:4,bottom:-4,near:.1,far:24})
  l.shadow.normalBias=.004
  l.shadow.bias=-.00009
 }
 scene.add(l)
}
light(0xffe3b6,2.12,-4,7,4,true)
light(0xcdeeff,.84,4,2,4)
light(0xffedbe,2.98,3,4,-4)
const plane=new T.Mesh(new T.PlaneGeometry(100,100),new T.ShadowMaterial({opacity:.18}))
plane.receiveShadow=true
plane.rotation.x=-Math.PI/2
plane.position.y=-.008
scene.add(plane)
const details=[
 ['合影','飞屋环游记','卡尔、小罗、凯文和道格'],
 ['卡尔','卡尔','Carl Fredricksen'],
 ['小罗','小罗','Russell'],
 ['凯文','凯文','Kevin'],
 ['道格','道格','Dug']
]
const names=['Carl','Russell','Kevin','Dug']
let inspect=false, playAt=-10000
let ref=0,closeup=false,emotion=0,blinkAt=-999,smile=.42,wonder=0
const smooth=x=>{const r=T.MathUtils.clamp(x,0,1);return r*r*(3-2*r)}
const pulse=(sec,a,b,c,d)=>smooth((sec-a)/(b-a))*(1-smooth((sec-c)/(d-c)))
const buttons=Array.from(document.querySelectorAll('#expressions button:not(#motion)'))
function sample(keys,t){
 const end=keys.findIndex(([time])=>time>=t)
 if(end<=0)return keys[0][1]
 const [a,u]=keys[end-1], [b,v]=keys[end]
 return u+(v-u)*smooth((t-a)/(b-a))
}
function setEmotion(i){
 if(i===3)blinkAt=performance.now()
 else emotion=i
 buttons.forEach((b,k)=>b.setAttribute('aria-pressed',emotion===k))
 dirty=true
}
buttons.forEach((b,i)=>b.onclick=()=>setEmotion(i))
$('#motion').onclick=()=>{inspect=!inspect;closeup=false;playAt=performance.now();show(selected)}
$('#closeup').onclick=()=>{inspect=false;closeup=!closeup;show(selected||1)}
function reference(i){
 ref=(i+7)%7
 $('#frame').src='./原图/'+(ref+1)+'.png'
 $('#count').textContent=(ref+1)+' / 7'
}
$('#compare').onclick=()=>{reference([0,1,4,3,5][selected]);$('dialog').showModal()}
$('#prev').onclick=()=>reference(ref-1)
$('#next').onclick=()=>reference(ref+1)
$('#close').onclick=()=>$('dialog').close()
const reduced=matchMedia('(prefers-reduced-motion: reduce)').matches
let crew=[],selected=0,width=6,height=2,center=new T.Vector3(),dirty=true
function resize(){
 const w=canvas.clientWidth,h=canvas.clientHeight,a=w/h
 const size=Math.max(width*1.16/a,height*Math.max(1.52,h/Math.max(128,h-312)))
 Object.assign(camera,{left:-a*size/2,right:a*size/2,top:size/2,bottom:-size/2})
 camera.updateProjectionMatrix()
 renderer.setSize(w,h,false)
 dirty=true
}
function idRear(){return selected===3||selected===4}
function reset(){
 camera.zoom=1
 camera.position.copy(center).add(new T.Vector3(inspect&&idRear()?7:0,closeup?.29:1.18,inspect&&idRear()?-6:10))
 orbit.target.copy(center)
 orbit.update()
 resize()
}
function show(id){
 if(selected!==id)inspect=false
 selected=id
 $('#motion').textContent=inspect?'返回':['动作','握杖','挥手','抖羽','摇尾'][id]
 $('#motion').setAttribute('aria-pressed',inspect)
 if(!id)closeup=false
 $('#closeup').setAttribute('aria-pressed',closeup)
 $('#closeup').textContent=closeup?'全身':'特写'
 $('#expressions').hidden=!id
 $('h1').textContent=details[id][1]
 $('#bio').textContent=details[id][2]
 for(let i=0;i<crew.length;i++)crew[i].visible=!id||id===i+1
 const box=new T.Box3()
 crew.filter(o=>o.visible).forEach(o=>box.expandByObject(o,true))
 const size=box.getSize(new T.Vector3())
 width=id?Math.max(size.x,size.z,size.y*.655):size.x
 height=size.y
 box.getCenter(center)
 if(closeup){
   const actor=crew[id-1]
   const point=[[.07,1.484,.255],[-.04,1.302,.13],[0,2.156,.313],[0,.874,.27]][id-1]
   center.copy(actor.localToWorld(new T.Vector3(...point)))
   width=[1.025,1.002,1.06,1.03][id-1]
   height=[1.023,.927,.765,.97][id-1]
 }
 if(inspect){
   const point=[[.574,.798,.426],[-.754,1.309,.17],[0,1.173,-.24],[.16,.59,-.208]][id-1]
   center.copy(crew[id-1].localToWorld(new T.Vector3(...point)))
   width=[.53,.857,1.77,1.49][id-1]
   height=width*.84
 }
 Array.from($('nav').children).forEach((b,i)=>b.setAttribute('aria-pressed',i===id))
 reset()
}
const bin=Uint8Array.from(atob($('#raw').textContent),v=>v.charCodeAt(0))
new GLTFLoader().parse(bin.buffer,'',data=>{
 scene.add(data.scene)
 crew=names.map(name=>data.scene.getObjectByName(name))
 data.scene.traverse(o=>{if(o.isMesh){
 o.castShadow=true;o.receiveShadow=true
 if(o.material.name==='glass')o.material.roughness=.32
 if(o.material.name==='skin'){
   o.material.roughness=.58
   o.material.onBeforeCompile=shader=>{
     shader.vertexShader='varying vec3 restP;\n'+shader.vertexShader.replace('#include <begin_vertex>','#include <begin_vertex>\nrestP=position;')
     shader.fragmentShader='varying vec3 restP;\n'+shader.fragmentShader.replace('#include <color_fragment>',`#include <color_fragment>
        float grain = fract(sin(dot(floor(restP*850.),vec3(15.657,28.185,9.23)))*1234.678);
        diffuseColor.rgb *= 1.0+0.041*(grain-.5);
        float rim = 1.-clamp(dot(normalize(vNormal), normalize(vViewPosition)), 0., 1.);
        diffuseColor.rgb += vec3(.118,.019,.006)*pow(rim,2.);
        `)
   }
 }
 }})
 const blob=document.createElement('canvas')
 blob.width=blob.height=128
 const c=blob.getContext('2d'),g=c.createRadialGradient(64,64,0,64,64,64)
 g.addColorStop(0,'rgba(36,24,10,.51)');g.addColorStop(.47,'rgba(48,25,6,.18)');g.addColorStop(1,'rgba(0,0,0,0)')
 c.fillStyle=g;c.fillRect(0,0,128,128)
 const tex=new T.CanvasTexture(blob)
 const heads=crew.map(o=>o.children.flatMap(n=>[n,...n.children]).find(n=>n.name.startsWith('Head')))
 heads.forEach(o=>o.userData.base=o.rotation.y)
 const faces=crew.map(group=>{
   const nodes=[]
   group.traverse(mesh=>{if(mesh.morphTargetDictionary){
      mesh.userData.restX=mesh.position.x
      nodes.push(mesh)
   }})
   return nodes
 })
 const shadows=crew.map((o,i)=>{
  const s=new T.Mesh(new T.PlaneGeometry(1,1),new T.MeshBasicMaterial({map:tex,depthWrite:false,transparent:true}))
  s.position.copy(o.position);s.rotation.x=-Math.PI/2
  s.scale.set([1.05,.95,.84,1.16][i],[.75,.74,.53,1.07][i],1)
  scene.add(s);return s
 })
 details.forEach(([name],i)=>{
  const b=document.createElement('button')
  b.textContent=name;b.onclick=()=>show(i)
  $('nav').appendChild(b)
 })
 show(Math.max(0,names.indexOf(location.hash.substring(1))+1)||(innerWidth<640&&!location.hash?2:0))
 $('#reset').onclick=()=>{orbit.autoRotate=false;$('#spin').setAttribute('aria-pressed','false');reset()}
 $('#spin').onclick=e=>{orbit.autoRotate=!orbit.autoRotate;e.target.setAttribute('aria-pressed',orbit.autoRotate);dirty=true}
 orbit.addEventListener('change',()=>dirty=true)
 addEventListener('resize',resize)
 let start
 canvas.addEventListener('pointerdown',e=>start=[e.clientX,e.clientY])
 canvas.addEventListener('pointerup',e=>{
  if(!start||Math.hypot(e.clientX-start[0],e.clientY-start[1])>5)return
  const ray=new T.Raycaster()
  ray.setFromCamera({x:e.clientX/innerWidth*2-1,y:1-e.clientY/innerHeight*2},camera)
  let o=ray.intersectObjects(crew.filter(o=>o.visible),true)[0]?.object
  while(o&&!crew.includes(o))o=o.parent
  if(o)show(selected?0:crew.indexOf(o)+1)
 })
 let last=-100
 renderer.setAnimationLoop(t=>{
  if(document.hidden||document.querySelector("dialog").open||t-last<48)return
  const delta=Math.min(.12,(t-last)*.001)
  last=t
  orbit.update(delta)
  const manual=pulse(t-blinkAt,0,83,125,258)
  if(!dirty&&reduced&&(!inspect||t-playAt>6930)&&t-blinkAt>370)return
  const mix=reduced?1:1-Math.exp(-12*delta)
  const sec=t*.001
  const tm=inspect?(reduced?Math.min(6.8,(t-playAt)/1000):(t-playAt)/1000%6.8):sec%6.8
  const autoSmile=reduced?.47:.18+.78*pulse(tm,2.1,3.19,4.37,5.69)
  smile+=mix*((emotion===1?1:emotion===2?0:autoSmile)-smile)
  wonder+=mix*((emotion===2?1:emotion===1||reduced?0:.82*pulse(tm,.6,1.1,1.57,2.2))-wonder)
  heads.forEach((o,i)=>{
    shadows[i].visible=crew[i].visible
    if(!crew[i].visible)return
    const phase=(sec+i*.51)%(3.83+.159*i)
    const blink=Math.max(manual,reduced?0:pulse(phase,1.33,1.403,1.429,1.531))
    const eyeTurn=reduced?0:pulse(tm,.47,.58,1.81,1.96)-pulse(tm,3.9,4.03,5.39,5.52)
    for(const node of faces[i]){
      const targets=node.morphTargetDictionary, weights=node.morphTargetInfluences
      for(const key in targets){
        weights[targets[key]]=gestures[key] ? (reduced&&!inspect?0:sample(gestures[key],tm/6.8)) : key==='Blink'?blink:(key==='Smile'?smile:wonder)*('Blink' in targets?1-blink:1)
      }
      if(node.name.toLowerCase().endsWith('iris')) node.position.x=node.userData.restX+eyeTurn*(i===1?.006:-.009)
    }
    if(!reduced){
      o.rotation.y=o.userData.base+(pulse(tm,.63,1.24,1.67,2.47)-pulse(tm,4.05,4.64,5.23,6.28))*[.107,-.162,.068,.199][i]
      o.rotation.z=([-.021,.034,.016,.131][i])*wonder
      o.rotation.x=([-.019,.037,-.042,.039][i])*smile
    }
  })
  renderer.render(scene,camera);dirty=false
 })
},()=>$('#bio').textContent='载入失败，请检查文件完整性')
