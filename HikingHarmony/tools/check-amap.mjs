// Run the actual non-visual adapter methods with a spy in place of the phone SDK.
// Never read local keys, connect to the network or assume that auth succeeded.
import assert from 'node:assert/strict'
import { stripTypeScriptTypes } from 'node:module'
import { readFileSync } from 'node:fs'
const source = name => readFileSync(new URL('../entry/src/main/ets/explore/'+name+'.ets', import.meta.url),'utf8')
const adapter = source('AMapLayer')
for (const pkg of ['map3d','common']) {
  assert.ok(adapter.match(new RegExp("import lazy \\{[^}]+\\} from '@amap/amap_lbs_"+pkg+"'")))
}
const methods = adapter.slice(adapter.indexOf('let nextMapID:'),adapter.indexOf('  build(){'))
  .replace('export struct','export class').replace(/@\w+(?:\('[^']+'\))?\s*/g,'')
const code = source('Models')+'\n'+source('ProviderGeometry').replace(/^import .*$/gm,'')+'\n'+methods+'}\n'+`
export const calls=[]
export const cfg={provider:'native',key:'',fail:false}
export const deviceInfo={abiList:'arm64-v8a'}
const AppStorage={get:()=>cfg.provider}
const amapKey=()=>cfg.key
const mapUnavailable=message=>calls.push('fallback')
const registerMapRevoke=handler=>cfg.revoke=handler
const AMapPrivacyShowStatus={DidShow:1}
const AMapPrivacyInfoStatus={DidContain:1}
const AMapPrivacyAgreeStatus={DidAgree:1,NotAgree:0}
const MapsInitializer={
  setApiKey(){calls.push('key');if(cfg.fail)throw Error('test failure')},
  updatePrivacyShow(a,b){calls.push('show'+a+b)},
  updatePrivacyAgree(c){calls.push('agree'+c)}
}
const CoordType={GPS:1}
const isBrowseId=id=>id.startsWith('cluster:')||id.startsWith('place:')
const browseBadge=p=>isBrowseId(p.id)
const BitmapDescriptorFactory={fromPixelMap:async b=>({getHeight:()=>100,getWidth:()=>200})}
class MarkerOptions {
  setPosition(value){this.position=value;return this}
  setAnchor(x,y){this.anchor=[x,y];return this}
  setTitle(label){this.title=label;return this}
  setFlat(flat){this.flat=flat;return this}
  setIcon(icon){this.icon=icon;return this}
  setInfoWindowEnable(){return this}
  setZIndex(){return this}
  setClickable(clickable){this.clickable=clickable}
}
class ArrayList extends Array { add(item){this.push(item)} }
const LineCapType={LineCapRound:3}
const LineJoinType={LineJoinRound:2}
class PolylineOptions {
  setWidth(value){this.width=value;return this}
  setColor(value){this.color=value;return this}
  setLineCapType(){return this}
  setLineJoinType(){return this}
  setZIndex(){return this}
  addAll(points){this.points=points;return this}
}
const MapType={MAP_TYPE_NORMAL:1,MAP_TYPE_SATELLITE:2}
class CoordinateConverter {
  from(type){calls.push('coord'+type)}
  static isAMapDataAvailable(){ return false }
}
class LatLng { constructor(latitude,longitude){this.latitude=latitude;this.longitude=longitude} }
const CameraUpdateFactory={newLatLngZoom:(target,zoom)=>({target,zoom})}

const MapViewManager={getInstance(){return {
  registerMapViewCreatedCallback(){calls.push('register')},
  unregisterMapViewCreatedCallback(){calls.push('unregister')}
}}}
`
const {AMapLayer,calls,cfg,deviceInfo,Pin,Point,Stroke}=await import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(code)).toString('base64'))
const mount = async () => {
  calls.length=0
  const layer=new AMapLayer()
  layer.getUIContext=()=>({getHostContext:()=>({getApplicationContext:()=>({})})})
  layer.aboutToAppear()
  await new Promise(r=>setTimeout(r,5))
  return layer
}
cfg.key='nonempty-fixture'
await mount()
assert.deepEqual(calls,[])
cfg.provider='amap'
cfg.key=' '
await mount()
assert.deepEqual(calls,['fallback'])
cfg.key='nonempty-fixture'
deviceInfo.abiList='x86_64'
await mount()
assert.deepEqual(calls,['fallback'])
deviceInfo.abiList='arm64-v8a'
cfg.fail=true
await mount()
assert.deepEqual(calls,['key','fallback'])
cfg.fail=false
const view=await mount()
assert.deepEqual(calls,['key','show11','agree1','coord1','register'])
const native={onCreate:()=>calls.push('create'),onResume:()=>calls.push('resume'),onDestroy:()=>calls.push('destroy'),
  onPause:()=>calls.push('pause'),getMapAsync:()=>{}}
calls.length=0
view.created(native,'other')
assert.deepEqual(calls,[])
view.created(native,view.name)
view.created(native,view.name)
view.foreground=false
view.pauseOrResume()
view.pauseOrResume()
view.foreground=true
view.pauseOrResume()
view.aboutToDisappear()
assert.deepEqual(calls,['create','resume','pause','resume','unregister','pause','destroy'])
cfg.provider='native'
calls.length=0
cfg.revoke()
assert.deepEqual(calls,['agree0'])
cfg.provider='amap'
const first=await mount()
const second=await mount()
cfg.provider='native'
calls.length=0
first.aboutToDisappear()
assert.deepEqual(calls,['unregister'])
second.aboutToDisappear()
assert.deepEqual(calls,['unregister','unregister','agree0'])
console.log('PASS AMap opt-in, no-key and unsupported ABI guards, initialization failure, independent view lifecycle')

// A camera position is not evidence that a tile has rendered.
cfg.provider='amap'
const camera=await mount()
const events=[]
let current={target:{latitude:27.4,longitude:114.2},zoom:11}
camera.widthVp=390
camera.map={
  getCameraPosition:()=>current,
  getMinZoomLevel:()=>3,
  getMaxZoomLevel:()=>20,
  getUiSettings:()=>({setLogoBottomMargin:n=>events.push(['logo',n])}),
  getProjection:()=>({getVisibleRegion:()=>({nearLeft:{longitude:113},nearRight:{longitude:113+390*360/(256*2**10)}})}),
  moveCamera:update=>events.push(['move',update.zoom]),
  animateCamera:update=>events.push(['animate',update.zoom])
}
camera.frame.zoom=10
camera.projected=frame=>events.push(['overlay',frame.zoom])
camera.moved=frame=>events.push(['user',frame.zoom])
camera.firstFrame()
assert.ok(!camera.ready)
assert.deepEqual(events,[['move',11],['overlay',10]])
camera.firstFrame(true)
assert.ok(camera.ready)
camera.render(current,true)
assert.ok(!events.some(e=>e[0]==='user'))
camera.touched=true
current.zoom=13
camera.render(current,true)
assert.deepEqual(events.at(-1),['user',12])
camera.frame=camera.sent
camera.target()
assert.deepEqual(events.at(-1),['user',12])
let style=1, labels=true,rotate=false,tilt=true
const noop=()=>{}
camera.map.getUiSettings=()=>({
  setZoomControlsEnabled:noop,setScaleControlsEnabled:noop,setCompassEnabled:noop,
  setMyLocationButtonEnabled:noop,setAllGesturesEnabled:noop,setLogoBottomMargin:noop,
  setRotateGesturesEnabled:value=>rotate=value,setTiltGesturesEnabled:value=>tilt=value
})
camera.map.getMapType=()=>style
camera.map.setMapType=value=>style=value
camera.map.showMapText=value=>labels=value
for (const [satellite,hybrid,type,text] of [[true,false,2,false],[true,true,2,true],[false,true,2,true],[false,false,1,true]]) {
  camera.satellite=satellite
  camera.hybrid=hybrid
  camera.configure()
  assert.deepEqual([style,labels,rotate,tilt],[type,text,false,false])
}
camera.rotatable=true
camera.configure()
assert.deepEqual([rotate,tilt],[true,false])
camera.map.getProjection=()=>({getVisibleRegion:()=>({
  nearLeft:{latitude:27.4,longitude:114.2},nearRight:{latitude:27.2,longitude:114.2}
})})
let angle
camera.projected=(frame,convert,rotation)=>angle=rotation
camera.render(current,false)
assert.ok(Math.abs(angle-Math.PI/2)<1e-9)
camera.aboutToDisappear()
console.log('PASS standard, satellite, hybrid, calibrated rotation and tilt lock')
console.log('PASS camera projection before first tile, SDK zoom correction, no viewport feedback loop')

// Exercise reconciliation independently of the SDK. A camera callback must not
// rebuild a texture or remove any geographic object while the map is moving.
const geo=await mount()
let attempts=0,released=0
geo.getUIContext=()=>({getComponentSnapshot:()=>({
  async createFromBuilder(){
    attempts++
    return {getImageInfoSync:()=>({size:{width:200,height:100}}),
      readPixelsSync(area){if(attempts===2)new Uint8Array(area.pixels).fill(255)},
      release(){released++}}
  }
})})
await geo.snapshot(new Pin('place:blank','test',new Point(0,0)),0)
assert.equal(attempts,2)
assert.equal(released,2)
console.log('PASS transparent snapshot retried, both pixel maps released')
const rendered=[], paths=[], changes=[]
const engine={
  addMarker(options) {
    const marker={ options, setClickable(value){options.clickable=value}, remove(){changes.push('drop')}, setTitle(label){options.title=label},setIcon(icon){changes.push('icon')},
      setPosition(p){changes.push('move');options.position=p},setAnchor(){} }
    rendered.push(marker)
    return marker
  },
  addPolyline(options){
    const path={ options, remove(){changes.push('erase')},setPoints(p){changes.push('path');options.points=p},
      setColor(){},setWidth(){} }
    paths.push(path)
    return path
  }
}
geo.map=engine
geo.calibrated=true
geo.getUIContext=()=>({vp2px:v=>v*3})
let images=0
const icon={getHeight:()=>180}
geo.snapshot=async()=>{images++;return icon}
const markers=async()=>{geo.updatePins(engine);await Promise.resolve()}
const a=new Point(27,113),b=new Point(28,114)
geo.pins=[new Pin('cluster:A','3 条线路',a),new Pin('cluster:B','3 条线路',b)]
await markers()
assert.equal(images,1)
assert.equal(rendered.length,2)
assert.deepEqual(rendered[0].options.anchor,[.5,1-24/180])
assert.equal(rendered[0].options.flat,false)
geo.pins.reverse()
await markers()
for(let i=0;i<120;i++) geo.render({target:{latitude:27,longitude:113+i/120},zoom:10+i/60},false)
assert.equal(rendered.length,2)
assert.deepEqual(changes,[])
geo.pins=[new Pin('cluster:new-key','4 条线路',b)]
await markers()
assert.equal(rendered.length,2)
assert.deepEqual(changes,['drop','icon'])
geo.pins=[new Pin('me','',a)]
await markers()
geo.pins=[new Pin('me','',b)]
await markers()
assert.equal(rendered.length,3)
assert.equal(changes.at(-1),'move')
geo.strokes=[new Stroke([a,b])]
geo.updateLines(engine)
geo.updateLines(engine)
assert.equal(paths.length,2)
assert.deepEqual(paths.map(p=>p.options.width),[18,9])
geo.strokes=[new Stroke([b,a])]
geo.updateLines(engine)
assert.equal(paths.length,2)
assert.deepEqual(changes.slice(-2),['path','path'])
geo.strokes=[]
geo.updateLines(engine)
assert.deepEqual(changes.slice(-2),['erase','erase'])
let resolve
geo.snapshot=()=>new Promise(r=>resolve=r)
geo.pins=[new Pin('place:pending','测试',a)]
await markers()
geo.pins=[]
await markers()
resolve(icon)
await Promise.resolve()
assert.equal(rendered.length,3)
assert.equal(geo.markers.size,0)
geo.snapshot=async()=>icon
geo.pins=[new Pin('cluster:C','2 处',a)]
await markers()
geo.snapshot=()=>new Promise(r=>resolve=r)
geo.pins=[new Pin('place:split','武功山',b)]
await markers()
assert.equal(geo.retiring.length,1)
assert.equal(rendered.at(-1).options.clickable,false)
resolve(icon)
await Promise.resolve()
assert.equal(geo.retiring.length,0)
assert.equal(geo.markers.size,1)
geo.aboutToDisappear()
console.log('PASS 120 camera frames without rebuilding native markers, icon reuse, incremental routes and stale icon suppression')
