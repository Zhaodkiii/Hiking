import {stripTypeScriptTypes} from 'node:module'
import {readFileSync} from 'node:fs'
import {strict as assert} from 'node:assert'
const read=path=>readFileSync(new URL('../entry/src/main/ets/'+path+'.ets',import.meta.url),'utf8')
const load=async code=>import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(code)).toString('base64'))
const {Actor,Vec}=await load(read('profile/TrailActing'))
let frames=0
for (let i=0;i<7;i++) for (let j=0;j<4;j++) {
 const rise=[0,0,0,0,0.33,0.28,0.21][i]
 const actor = new Actor(i,j,rise)
 for(let frame=0;frame<330;frame++){
  actor.step(frame/30,frame/30-5)
  for (const joint of ['head','torso','load','reach','palm','forearm','shoulders','pole','rest']){
   const {position,rotation}=actor[joint]
   assert.ok(Object.values(position).every(Number.isFinite))
   assert.ok(Math.abs(Math.hypot(...Object.values(rotation))-1)<1e-8)
  }
  if(j===2){
   const tip = new Vec(-0.45,0.012,0.405)
   const actual = actor.pole.point(new Vec(-0.45,(0.012-rise)*actor.poleLength,0.405))
   assert.ok(tip.minus(actual).length()<1e-8)
  }
  assert.ok(actor.blink>0&&actor.blink<=1.1)
  assert.ok(actor.wink>=0 && actor.wink<=1)
  assert.ok(actor.closed>=0 && actor.closed<=1)
  assert.ok(actor.closed+actor.wink<=1+1e-7)
  assert.ok(Number.isFinite(actor.shift) && Number.isFinite(actor.bend))
  frames++
 }
}
console.log('Finite joint positions, normalized rotations, planted pole and blinks',frames)
const api=read('core/Api')
const {publicRegions:r}=await load('const encoder={encodeInto:value=>new TextEncoder().encode(value)};\n'+api.slice(api.indexOf('class PublicRegions'),api.indexOf('class HikingApi')))
const url='hiking/regions/?limit=100'
assert.ok(r.matches('GET',url,''))
for(const [method,path,bearer] of [['POST',url,''],['GET',url,'token'],['GET','hiking/me/profile/',''],['GET',url+'&q=foo','']])assert.ok(!r.matches(method,path,bearer))
const headers={'Cache-Control':'private, max-age=86400, stale-while-revalidate=518400'}
r.store(0,'{"items":[]}',headers)
assert.equal(r.read(),'{"items":[]}')
r.clear()
r.store(0,'old',headers)
assert.equal(r.read(),'')
for(const value of ['https://example.com','access_token','avatar_url']) {
 r.store(r.version,value,headers)
 assert.equal(r.read(),'')
}
for(const c of ['max-age=24, no-store','no-cache, max-age=120', 'no-store','max-age=0','']) {
 r.store(r.version,'ok',{'cache-control':c})
 assert.equal(r.read(),'')
}
console.log('Cache exclusions and invalidation passed')
const {yearSummary,slopes}=await load(read('profile/Annual').split('@Component')[0].replace(/^import .*$/gm,''))
const h={id:'2045af9b-3d71-4bfd-a972-fa7a01c24af1',totals:{ascent:43.6,meters:1234},active:123456,start:Date.parse('2025-12-31T16:00:00Z'),importedHistory:true}
const cloud={year:2026,activity_ids:[],count:0,seconds:0,ascent:0,months:Array(12).fill(0)}
assert.equal(yearSummary([h],cloud).months[0],1234)
assert.equal(cloud.months[0],0)
assert.equal(yearSummary([h,h],cloud).count,1)
assert.equal(yearSummary([{...h,imported:true}],cloud).count,0)
assert.equal(yearSummary([{...h,importedHistory:false}],cloud).count,0)
assert.equal(yearSummary([{...h,start:h.start-1}],cloud).count,0)
assert.equal(yearSummary([h],{...cloud,activity_ids:[h.id.toUpperCase()]}).count,0)
assert.equal(yearSummary([h],{...cloud,activity_ids:undefined}).count,0)
assert.deepEqual(slopes([0,1,0]),[1,0,-1])
console.log('Annual month boundaries, cloud deduplication, local imports, GPX exclusions and trend slopes passed')

// Compare the literal keyframe data and the motion period to the iOS source.
// A renderer can be numerically stable and still follow the wrong animation.
const swiftSource = readFileSync(new URL('../../HikingApp/HikingAppClient/Features/Plaza/TrailActing.swift', import.meta.url),'utf8')
const scoreBlock = swiftSource.split('static let scores: [[Pose]] = [')[1].split('\n    ]')[0]
const swiftRows = [...scoreBlock.matchAll(/\.init\(([^)]+)\)/g)].map(m=>m[1].split(',').map(Number))
const {scores,durations} = await load(read('profile/TrailActing')+'\nexport {scores,durations}')
assert.deepEqual(scores.flat(),swiftRows)
assert.deepEqual(durations,swiftSource.match(/duration = \[([\d., ]+)\]/)[1].split(',').map(Number))
assert.equal(scores.length,7)
for(const [i,duration] of durations.entries()){
  const photographer=new Actor(i,1,0)
  photographer.step(duration*2.5/8,-1)
  assert.equal(photographer.wink,1)
  assert.equal(photographer.closed,0)
  const walker=new Actor(i,0,0)
  walker.step(duration*1.72/8,-1)
  assert.equal(walker.wink,i===3||i===5?1:0)
}
for (const score of scores) {
  assert.equal(score[0][0],0)
  assert.ok(score.every((p,i)=>p.length===8 && p[0]<8 && (!i||p[0]>score[i-1][0])))
}
const { WardrobeLayout, rotateByDrag }=await load(read('profile/WardrobeLayout'))
for (const height of [320,402,568,640,724,874,992,1120]) {
  const spec = new WardrobeLayout(height)
  assert.ok(Math.abs(spec.panel+spec.viewer-height)<1e-8)
  assert.ok(spec.viewer>spec.avatar+spec.top+44)
  assert.equal(spec.avatar,spec.compact ? 48 : 66)
}
assert.ok(Math.abs(new WardrobeLayout(874).viewer-499.395)<1e-7)
assert.ok(Math.abs(rotateByDrag(10,Math.PI*92)-190)<1e-8)
assert.ok(Math.abs(rotateByDrag(-10,-Math.PI*92)+190)<1e-8)
assert.ok(Math.abs(rotateByDrag(0,5*Math.PI*92)-180)<1e-8)
console.log('PASS',swiftRows.length,'Swift poses, seven durations, responsive wardrobe sizing and drag rotation')

// Keep monthly trends bounded between adjacent monthly values, including
// empty months and isolated peaks, just as the iOS monotone interpolation.
for(const values of [Array(12).fill(0),[0,0,12,0,2,18,3,0,0,0,0,1],[0,1,5,12,12,12,19,41,3,1,0,0]]) {
 const m=slopes(values)
 for(let i=0;i<11;i++) {
  const a=values[i],b=values[i+1]
  for(let step=0;step<=100;step++) {
   const t=step/100,u=1-t
   const y=a*u*u*u+3*(a+m[i]/3)*u*u*t+3*(b-m[i+1]/3)*u*t*t+b*t*t*t
   assert.ok(y>=Math.min(a,b)-1e-8 && y<=Math.max(a,b)+1e-8)
  }
 }
}
console.log('PASS monthly trend including flat, isolated and repeated values')
