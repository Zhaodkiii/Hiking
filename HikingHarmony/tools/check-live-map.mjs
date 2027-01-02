// Check the production ArkTS path model without fetching a map, location or chat history.
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {stripTypeScriptTypes} from 'node:module'
const source=page=>readFileSync(new URL('../entry/src/main/ets/explore/'+page+'.ets',import.meta.url),'utf8')
const code=source('Models')+'\n'+source('LiveTracks').replace(/^import .*$/gm,'')
const {LiveTracks,LiveRouteVisibility,nearbyBadges,teamCell,segmentDistance,tint,projectX,projectY}=await import('data:text/javascript;base64,'+
  Buffer.from(stripTypeScriptTypes(code)).toString('base64'))
const place={center_lat:27,center_lon:114,name:'武功山'}
const route=(version_id,coordinates)=>({version_id,geometry:{type:'MultiLineString',coordinates}})
const first=route('first',[[[114,27],[114.1,27.1]],[[114.2,27.2],[114.3,27.3]]])
const loop=route('loop',[[[114.4,27],[114.31,27.1],[114.40001,27.00001]]])
const all=[first,loop]
const overview=new LiveTracks(all,place,'')
assert.deepEqual(overview.versions,['first','first','loop'])
assert.equal(overview.pins[0].label,place.name)
assert.equal(overview.firstActive,-1)
const active=new LiveTracks(all,place,'first')
assert.deepEqual(active.versions,['loop','first','first'])
assert.equal(active.firstActive,1)
assert.deepEqual(active.lines.map(s=>s.color),[tint(1),tint(0),tint(0)])
assert.deepEqual(active.pins.map(pin=>pin.id),['start','end'])
assert.deepEqual(new LiveTracks(all,place,'loop').pins.map(pin=>pin.id),['start'])
const full=route('first',[[[114,27],[114.05,27.049],[114.1,27.1]]])
const upgraded=new LiveTracks(all,place,'first',full.geometry)
assert.equal(upgraded.selected[0].points.length,3)
assert.equal(active.selected.length,2)
assert.equal(active.selected[0].points.length,2)
assert.equal(segmentDistance(3,4,0,0,0,0),5)
assert.equal(segmentDistance(100,11,0,0,200,0),11)
assert.equal(segmentDistance(100,13,0,0,200,0),13)
for (const [width,height,editing] of [[360,740,false],[430,900,false],[690,1024,false],[368,490,true]]) {
  const frame=active.camera(place,width,height,editing)
  for(const line of active.selected) for(const point of line.points) {
    const x=width/2+(projectX(point.lon)-projectX(frame.lon))*frame.scale()
    const y=height/2+(projectY(point.lat)-projectY(frame.lat))*frame.scale()
    assert.ok(x>=38-1e-6 && x<=width-96+1e-6)
    assert.ok(y>=Math.min(height*.31,156)-1e-6 && y<=height-Math.min(height*.49,editing ? 174 : 356)+1e-6)
  }
}
assert.equal(new LiveTracks([],place,'').camera(place,390,844).lat,27)
console.log('PASS live route selection, detail isolation, segmented lines, 25 m loop cutoff, 12 vp hit radius, camera insets')

// Replay optional visitor sessions against local stubs. A closed card may
// receive a delayed response but can never show the returned statistics.
const inspection=source('LiveHike').split('@Component')[0].replace(/^import .*$/gm,'')
const fakes=`
export let requests=[]
export let result={available:false}
export function setResult(payload){result=payload}
const api={get:async path=>{requests.push(path);return JSON.stringify(result)}}
`
const inspector=await import('data:text/javascript;base64,'+
  Buffer.from(stripTypeScriptTypes(fakes+inspection)).toString('base64'))
const sid='00000000-0000-4000-8000-000000000001'
const activity='00000000-0000-4000-8000-000000000002'
const prior=new inspector.MemberActivity()
let current=false
const request=(id=sid)=>inspector.snapshot(id,'',prior,()=>current)
assert.equal((await request()).stats,undefined)
current=true
assert.equal((await request('invalid')).stats,undefined)
assert.deepEqual(inspector.requests,[])
assert.equal((await request()).stats,undefined)
assert.deepEqual(inspector.requests,['hiking/live/'+sid+'/'])
inspector.setResult({available:true,activity,summary:{distance:780,status:'paused'}})
const inFlight=request()
current=false
assert.equal((await inFlight).stats,undefined)
current=true
assert.equal((await request()).stats.status,'paused')
inspector.setResult({available:true,activity,summary:{},track:{size:25,url:'http://invalid.example/track'}})
await assert.rejects(request(),/无效文件/)
console.log('PASS live session scope, stale response suppression and private object URL guard')

const present={mine:false,expires:101}
const mine={mine:true,expires:101}
const expired={mine:false,expires:100}
for(const preview of [true,false]){
  for(const roster of [[],[expired],[mine],[mine,present]]) {
    const state=new LiveRouteVisibility(true)
    assert.equal(state.visible,false)
    if(preview)state.preview()
    assert.equal(state.visible,preview)
    state.receive(roster,100)
    assert.equal(state.visible,!roster.includes(present))
    state.preview()
    state.receive(roster.includes(present)?[]:[present],100)
    assert.equal(state.visible,!roster.includes(present))
  }
}
for(const choice of [true,false]){
  const state=new LiveRouteVisibility(true)
  state.choose(choice)
  state.preview()
  state.receive(choice?[present]:[],100)
  assert.equal(state.visible,choice)
  const restored=new LiveRouteVisibility(false,choice)
  restored.receive(choice?[present]:[],100)
  assert.equal(restored.visible,choice)
}
console.log('PASS live visibility, initial roster, late response, expiry, manual override and return')

const team=(id,lon,expires)=>({id,label:id,point:{lat:27,lon},expires})
const markers=nearbyBadges([team('A',114,102),team('A',114,102),team('B',114,103),team('C',115,104),team('D',116,100)],100)
assert.deepEqual(markers.map(m=>m.label),['2 支队伍','C'])
assert.equal(markers[0].id,teamCell(team('A',114,102)))
assert.equal(nearbyBadges([team('A',114,102),team('B',114,103)],102)[0].label,'B')
console.log('PASS nearby team cells, deduplication and expiry')
