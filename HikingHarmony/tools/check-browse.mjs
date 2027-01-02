// Exercise the same viewport, summaries and owner boundaries used on the phone.
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import assert from 'node:assert/strict'
const src = name => readFileSync(new URL('../entry/src/main/ets/explore/'+name+'.ets',import.meta.url),'utf8')
const model=src('Models')+'\nexport const api={userId:"demo"}\n'+src('HomeBrowse')
  .replace(/^import .*$/gm,'').split('export interface SearchItem')[0]
const {api,Frame,Point,Pin,groupBadges,BrowseState,storeBrowse,clusterTarget,highlightedParts,searchMetrics,metrics,summary,recentFrame,projectY} =
  await import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(model)).toString('base64'))
const c = {lat:27.47,lon:114.13,places:2,routes:4}
for (const w of [320,366,402,640]) {
  for (const z of [3,8,10.1,12]) {
    const frame=clusterTarget(c,new Frame(c.lat,c.lon,z),w,150)
    assert.equal(frame.lon,c.lon)
    const dy=(projectY(c.lat)-projectY(frame.lat))*frame.scale()
    assert.ok(Math.abs(dy+75)<.001)
    const span=40075016.69*Math.cos(c.lat*Math.PI/180)*w/frame.scale()
    assert.ok(span>=19999.99 && span<=1500000.01)
  }
}
const state=new BrowseState()
state.owner=api.userId
state.frame=new Frame(30,100,14)
state.original=new Frame(26,115,10)
storeBrowse(state)
assert.equal(recentFrame().lon,115)
recentFrame().lon=108
assert.equal(recentFrame().lon,115)
api.userId='other'
assert.equal(recentFrame(),undefined)
const sample={distance_m:6200,ascent_m:160,estimated_duration_s:6000,difficulty:'easy'}
assert.equal(summary(sample),'简单 · 6.2 km · 爬升 160 m')
assert.ok(metrics(sample).includes('预计 1 小时 40 分钟'))
console.log('PASS cluster zoom and unobscured center, owner-scoped camera, route metrics')
const view=new Frame(27,110,10)
const badge=(id,dx,dy=0)=>new Pin(id,id,view.shift(-dx,-dy))
for (const [a,b,radius] of [['place:a','route:b',145],['place:a','place:b',145],['route:a','route:b',80]]) {
  const grouped=groupBadges([badge(a,0),badge(b,radius-0.01,43.99)],view)
  assert.equal(grouped.length,1)
  assert.equal(grouped[0].badge().label,'2 处')
  assert.equal(groupBadges([badge(a,0),badge(b,radius+.01)],view).length,2)
  assert.equal(groupBadges([badge(a,0),badge(b,0,44.01)],view).length,2)
}
const near=groupBadges([badge('place:a',0),badge('place:b',1)],view)[0]
assert.equal(near.target(366,810,150),undefined)
const pair=[badge('place:a',-29),badge('place:b',29)]
for(const width of [320,366,402,640]) {
  const group=groupBadges(pair,view)[0]
  assert.equal(groupBadges(pair,group.target(width,810,150)).length,2)
}
console.log('PASS home badge boundaries, close-place chooser and fit-to-expand')
assert.deepEqual(highlightedParts('武功山 · 武功山',' 武功山 '),['','武功山',' · ','武功山',''])
assert.deepEqual(highlightedParts('Path · PATH','path'),['','Path',' · ','PATH',''])
assert.deepEqual(highlightedParts('山峰',''),['山峰'])
assert.equal(searchMetrics(sample),'6.2 km · 爬升 160 m · 预计 1小时40分钟')
console.log('PASS repeated title highlights and route search metrics')

const reverse=groupBadges([...pair].reverse(),view)[0]
assert.deepEqual(reverse.badge(),groupBadges(pair,view)[0].badge())
assert.deepEqual(reverse.entries,[...pair].reverse())
pair[1].browseCount=3
assert.equal(groupBadges(pair,view)[0].badge().id,'group:place:b')
assert.equal(groupBadges([...pair].reverse(),view)[0].badge().id,'group:place:b')
console.log('PASS stable anchor and selection order after distance reordering')
