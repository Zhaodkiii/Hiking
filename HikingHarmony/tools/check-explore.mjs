// Run with node >= 23.6 from any working directory. The optional local mode only
// reads the isolated demo_server fixture catalogue, never external routes or tiles.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { execFileSync } from 'node:child_process'
const load = async name => {
  let source = readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8')
  if (name === 'explore/ProviderGeometry') {
    const models = readFileSync(new URL('../entry/src/main/ets/explore/Models.ets',import.meta.url),'utf8')
    source = source.replace(/^import .* from '\.\/Models'/, () => models)
  }
  return import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
}
const { Point, Frame, decodeLines, fit, paths, distance, duration, level, styleName,
        projectY, latitude, release, contains, sampleAt, placePhotos, clusterVisitors, Pin } = await load('explore/Models')

// Cases from the iOS panel, map window, and Android's verified area checks.
for (const lat of [-85, -44, 0, 27.45, 85]) assert.ok(Math.abs(latitude(projectY(lat)) - lat) < 1e-9)
const center = new Frame(27.47, 114.13, 12)
const pan = center.shift(78, -200).shift(-78, 200)
assert.ok(Math.abs(pan.lat - center.lat) < 1e-8 && Math.abs(pan.lon - center.lon) < 1e-8)
const {displayZoom,wgsCenter,sameView,Glide,zoomAt,screenAngle,MapAxes} = await load('explore/ProviderGeometry')
// No provider is contacted here. Test the viewport adapter with different vp
// widths, wrapped longitudes and a known, nonconstant display offset.
for (const zoom of [3,8.25,15,18]) for (const width of [220,390,768]) {
  const left = 179.9999
  const right = left + width * 360 / (256 * 2**zoom)
  assert.ok(Math.abs(displayZoom(width,left,right > 180 ? right - 360 : right)-zoom)<1e-7)
}
assert.ok(Number.isNaN(displayZoom(0,10,15)))
assert.ok(Number.isNaN(displayZoom(390,10,10)))
for (const angle of [0,Math.PI/4,Math.PI/2,-Math.PI/2,Math.PI]) {
  const dx=Math.cos(angle)*0.01, dy=Math.sin(angle)*0.01
  const axes=new MapAxes(screenAngle(new Point(0,0),new Point(latitude(.5+dy),dx*360)))
  assert.ok(Math.abs(axes.x(dx,dy)-.01)<1e-9)
  assert.ok(Math.abs(axes.y(dx,dy))<1e-9)
  assert.ok(Math.abs(axes.y(-dy,dx)-.01)<1e-9)
}
assert.equal(screenAngle(new Point(0,179),new Point(0,-179)),0)
assert.ok(Number.isNaN(screenAngle(new Point(0,0),new Point(0,0))))
const warped = p => new Point(p.lat+0.001*Math.sin(p.lat),p.lon+0.003*Math.cos(p.lon))
const restored = wgsCenter(warped(center),warped)
assert.ok(sameView(center,new Frame(restored.lat,restored.lon,center.zoom)))
assert.ok(!sameView(center,new Frame(restored.lat,restored.lon,center.zoom+1)))
assert.equal(wgsCenter(center,p=>p).lon,center.lon)
assert.equal(new Glide(42,38,390,810).duration,0)
const drift=new Glide(12900,-35700,390,810)
assert.ok(drift.x > 0 && drift.x <= 390 && drift.y < 0 && drift.y >= -810)
const pinch=zoomAt(center,2.5,12,43,36,-29)
const anchor=center.shift(-12,-43)
assert.ok(Math.abs(pinch.shift(-36,29).lat-anchor.lat)<1e-7)
assert.ok(Math.abs(pinch.shift(-36,29).lon-anchor.lon)<1e-7)
assert.equal(zoomAt(center,1024,0,0,0,0).zoom,18)
assert.equal(zoomAt(center,1/4096,0,0,0,0).zoom,2)
console.log('PASS provider camera calibration, date line and WGS84 viewport round trip')
const bounds = new URLSearchParams(center.query(390, 810))
assert.ok(Number(bounds.get('north')) > 27470 && Number(bounds.get('south')) < 27470)
assert.ok(Number(bounds.get('east')) > 114130 && Number(bounds.get('west')) < 114130)
assert.equal(release(0, 28, -1400, 610, 260), 610)
assert.equal(release(610, 573, 1600, 610, 260), 0)
assert.equal(release(610, 607, 2200, 610, 260), 260)
assert.equal(release(0, 100, 0, 610, 260), 0)
assert.equal(release(0, 240, -1390, 610, 260), 260)
assert.deepEqual(decodeLines({ type:'LineString', coordinates:[[114, 27], [115, 28]] })[0][0], new Point(27, 114))
for (const coords of [[[0,0]], [[0,0],[0,0]], [[0,0],[1,91]], [[0,0],[181,1]]]) {
  assert.throws(() => decodeLines({type:'LineString', coordinates:coords}))
}
const ring = [[0,0],[8,0],[8,8],[0,8],[0,0]]
const hole = [[1,1],[2,1],[2,2],[1,2],[1,1]]
const shape = {type:'Polygon', coordinates:[ring,hole]}
assert.equal(contains(shape,new Point(4,4)), true)
assert.equal(contains(shape,new Point(1.3,1.6)), false)
assert.equal(contains(shape,new Point(10,10)), false)
assert.equal(contains({type:'Polygon',coordinates:[ring.slice(1)]}, new Point(4,4)), false)
assert.equal(contains({type:'MultiPolygon',coordinates:[[hole],[ring]]}, new Point(5,6)), true)
const runs = [[{distance_m:0,altitude_m:100},{distance_m:500,altitude_m:170}],
              [{distance_m:800,altitude_m:900}],
              [{distance_m:1000,altitude_m:145},{distance_m:1500,altitude_m:161}]]
assert.equal(sampleAt(runs).altitude_m,170)
assert.equal(sampleAt(runs,810).distance_m,1000)
assert.equal(sampleAt(runs,680).distance_m,500)
assert.equal(sampleAt(runs,-1).distance_m,0)
assert.equal(sampleAt(runs,2000).distance_m,1500)
assert.equal(sampleAt([runs[1]]),undefined)
assert.deepEqual(placePhotos({cover_photo_url:'https://example.org/a',guide:{photos:[
  'https://example.org/a','https://example.org/b','file:///tmp/image','']}}),['https://example.org/a','https://example.org/b'])
const visitors = [new Pin('A','A',new Point(27,114)),new Pin('B','B',new Point(27.001,114.001))]
visitors[0].outfit={style:2,hair:1,hat:0,coat:4,gear:2,skill:3}
assert.deepEqual(clusterVisitors(visitors,new Frame(27,114,18))[0].outfit,visitors[0].outfit)
assert.equal(clusterVisitors(visitors,new Frame(27,114,12))[0].members.length,2)
assert.equal(clusterVisitors(visitors,new Frame(27,114,18)).length,2)
assert.deepEqual(visitors[0].members,[])
console.log('PASS segmented elevation peak, nearest distance, gallery URLs and live map clusters')
console.log('PASS map projection, WGS84 segments, panel detents, verified boundary and holes')

if (process.argv.includes('--local')) {
  const pid = execFileSync('lsof',['-nP','-t','-iTCP:18291','-sTCP:LISTEN'],{encoding:'utf8'}).trim().split('\n')[0]
  assert.match(execFileSync('ps',['-p',pid,'-o','command='],{encoding:'utf8'}), /demo_server\.py --fixtures(?:\s|$)/)
  const { decode } = await load('core/Protocol')
  const call = async path => {
    const response = await fetch('http://127.0.0.1:18291/api/v1/hiking/' + path,{redirect:'error'})
    return JSON.parse(decode(response.status,await response.text()))
  }
  const overview = await call('map-window/?' + new Frame().query(390,810) + '&layer=mixed&distance=all&region=')
  assert.ok(overview.clusters.some(c => c.places > 0))
  const target = encodeURIComponent('武功山')
  const matches = await call('destinations/?limit=30&q=' + target)
  const place = matches.items.find(p => p.name === '武功山')
  assert.ok(place?.id)
  const detail = (await call('spatial-catalog/?destinations=' + place.id)).items[0]
  assert.equal(detail.id,place.id)
  const routes = (await call('destinations/' + place.id + '/routes/?limit=100&relation=all')).items
  const trail = routes.find(t => t.title.startsWith('草甸环线'))
  const route = await call('routes/' + trail.id + '/')
  assert.equal(route.demo,true)
  assert.equal(styleName(route),'环线')
  assert.equal(level(route),'简单')
  assert.equal(duration(route.estimated_duration_s),'1 小时 40 分钟')
  assert.equal(distance(route),'6.2')
  const lines = paths(routes)
  const frame = fit(lines)
  const local = await call('map-window/?' + frame.query(390,810) + '&layer=mixed&distance=all')
  assert.ok(local.items.some(t => t.id === route.id))
  const current = new Date(Date.now() + 8*3600000).toISOString().slice(0,10)
  const preview = await call('outings/calendar/?destination_id=' + place.id + '&day=' + current + '&days=7&plaza=true')
  assert.ok(preview.teams.length > 0 && Array.isArray(preview.people))
  assert.ok(preview.teams.every(t => t.day && t.size && t.capacity && t.departure))
  console.log('PASS local Django, map clusters, search, detail, route version, calendar',
    routes.length,'routes', preview.teams.length,'teams')
}

// Exercise the actual Home request and marker methods, without a device/network.
// Explicit resolvers let older viewport requests finish after the newest one.
{
  const source = readFileSync(new URL('../entry/src/main/ets/explore/Explore.ets', import.meta.url),'utf8')
  const slice = (from,to) => source.slice(source.indexOf(from),source.indexOf(to,source.indexOf(from)))
  const methods = [
    slice('const layers:', 'const lengths:'),
    'export const requests=[], api={userId:"fixture",get:path=>new Promise((resolve,reject)=>requests.push({path,resolve,reject}))}',
    'export class Home {',
    slice('  private change(', '  private ordered('),
    slice('  private clusterId(', '  private setChoices('),
    'badgeGroups(){return []}',
    '}',
  ].join('\n')
  const Home = Function('Point','Pin',stripTypeScriptTypes(methods.replaceAll('export ',''))+';return {Home,api,requests}')(Point, Pin)
  const home = Object.assign(new Home.Home(), {
    owner:'fixture',region:'',length:0,layer:0,scope:0,searching:false,term:'',serial:0,
    frame:center,widthVp:390,high:810,first:false,restoreY:0
  })
  home.bearing=Math.PI/2
  home.provider='native'
  assert.equal(home.queryBounds(),center.query(390,810))
  home.provider='amap'
  assert.equal(home.queryBounds(),center.query(810,390))
  home.bearing=-Math.PI/4
  assert.equal(home.queryBounds(),center.query(1200/Math.SQRT2,1200/Math.SQRT2))
  home.bearing=0
  const a = {lat:27,lon:114,places:1,routes:0}
  const b = {lat:28,lon:115,places:2,routes:1}
  const respond = (i,clusters)=>Home.requests[i].resolve(JSON.stringify({items:[],clusters}))
  const first = home.fetchPage(false)
  respond(0,[a,b])
  await first
  const pins=home.markers()
  home.cursor='stale'
  home.change(center.shift(-16,32))
  clearTimeout(home.timer)
  assert.equal(home.cursor,'')
  const old = home.fetchPage(false)
  assert.deepEqual(home.markers(),pins)
  home.frame=center.shift(-32,32)
  const current = home.fetchPage(false)
  assert.deepEqual(home.markers(),pins)
  respond(2,[b,a])
  await current
  respond(1,[])
  await old
  assert.deepEqual(home.markers(),pins.slice().reverse())
  const failed = home.fetchPage(false)
  Home.requests[3].reject(new Error('offline'))
  await failed
  assert.equal(home.error,true)
  assert.deepEqual(home.markers(),pins.slice().reverse())
  home.layer=1
  const filtered = home.fetchPage(false)
  assert.deepEqual(home.markers(),[])
  Home.api.userId='another'
  respond(4,[a])
  await filtered
  assert.deepEqual(home.markers(),[])
  console.log('PASS rotated viewport bounds, stable badges, reordered responses, stale cursor, failure, filters and account isolation')
}
