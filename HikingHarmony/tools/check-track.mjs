// Mirrors Android TrackEngineTest and the iOS HikingWaypointFix boundaries.
// Native location, camera, storage and network are not mocked or exercised here.
import assert from 'node:assert/strict'
import { stripTypeScriptTypes } from 'node:module'
import { readFileSync } from 'node:fs'
import { gzipSync, gunzipSync } from 'node:zlib'
const src = name => readFileSync(new URL('../entry/src/main/ets/recording/' + name + '.ets', import.meta.url), 'utf8')
const source = src('Track') + '\n' + ['Gpx','Cloud','Replay','PublicationPath'].map(n => src(n).replace(/^import .*$/gm,'')).join('\n')
const { fixStatus, compactDistance, routeDistance, Point, TrackEngine, Totals, ReplayPath, PublicationPath, Guidance, validMark, encodeTrack, decodeTrack, parseGpx } =
  await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
const start = 1700000000000
const point = (m, s, z, a = 4) => {
  const p = new Point(0, m / 6371008.8 * 180 / Math.PI, start + s * 1000, a)
  p.speed = 1
  if (z !== undefined) { p.height = z; p.vertical = 2 }
  return p
}
assert.equal(fixStatus(undefined,start),'等待定位')
assert.equal(fixStatus(point(0,0,0,-1),start),'等待定位')
assert.equal(fixStatus(point(0,0,0,50),start+30000),'GPS')
assert.equal(fixStatus(point(0,0,0,51),start+30000),'定位较弱')
assert.equal(fixStatus(point(0,0,0,51),start+30001),'上次定位')
assert.deepEqual([0,1.4,1.5,999.4,1000,1432].map(compactDistance),['0','1','2','999','1.00','1.43'])
console.log('PASS iOS recording GPS status and compact distances')
const near = (actual, expected) => assert.ok(Math.abs(actual - expected) < 1e-5, actual + ' != ' + expected)
const feed = (engine, m, s, z) => engine.ingest(point(m, s, z), start + s * 1000)
function test(name, action) {
  const totals = new Totals()
  action(new TrackEngine(start, totals), totals)
  console.log('PASS', name)
}
test('precision and timestamp gate', (engine, t) => {
  for (const p of [point(1,0,0,51), point(NaN,0), point(1,-1), point(1,5)]) {
    assert.equal(engine.ingest(p,start).length,0)
  }
  assert.equal(feed(engine,0,0).length,1)
  assert.equal(feed(engine,6,5).length,1)
  assert.equal(feed(engine,1,2).length,0)
  near(t.meters,6)
})
test('isolated jump', (e,t) => {
  feed(e,0,0)
  assert.equal(feed(e,300,1).length,0)
  feed(e,4,3)
  near(t.meters,4)
})
test('signal loss never bridges segments', (e,t) => {
  feed(e,0,0,0)
  feed(e,5,5,0)
  const [p] = feed(e,700,130,800)
  assert.equal(p.reason,'signal_recovered')
  assert.equal(p.segment,1)
  near(t.meters,5)
  near(t.ascent,0)
})
test('pause, resume and altitude discontinuity', (e,t) => {
  feed(e,0,0,0)
  feed(e,10,10,5)
  const next = new TrackEngine(start + 20000, t, 1)
  assert.equal(feed(next,800,20,550)[0].segment,1)
  feed(next,805,25,550)
  near(t.meters,15)
  near(t.moving,15)
  near(t.ascent,5)
})
test('marker age and accuracy', e => {
  const p = point(0,0,0,90)
  assert.equal(e.ingest(p,start).length,0)
  assert.ok(validMark(p,start + 5000))
  assert.ok(!validMark(p,start + 5001))
  assert.ok(!validMark(point(0,0,0,101),start))
})
test('reference arrival, deviation, recovery and weak signal', () => {
  const g = new Guidance()
  const route = [point(0,0),point(100,1)]
  const update = (m, s) => g.update(point(m,s),route,start+s*1000)
  update(500,1)
  assert.match(g.status,/距线路/)
  update(25,2)
  update(190,3)
  update(195,7)
  assert.equal(g.status,'在线路上')
  update(190,11)
  assert.ok(g.outside)
  update(80,14)
  assert.ok(g.outside)
  update(70,18)
  assert.equal(g.status,'在线路上')
  g.update(point(0,20,0,31),route,start+20000)
  assert.equal(g.status,'定位信号弱')
})
test('reference progress, distance labels and fix timestamps', () => {
  assert.deepEqual([-1,0,98.5,999.8,1000,1460].map(routeDistance), ['0 m','0 m','99 m','1000 m','1.0 km','1.5 km'])
  const g = new Guidance()
  const route = [0,0,50,200].map(m => point(m,0))
  g.update(point(90,2),route,start+3000)
  assert.equal(g.updatedAt,start+2000)
  near(g.progress.along,90)
  near(g.progress.remaining,110)
  assert.equal(g.progress.segmented,false)
  g.update(point(70,1),route,start+3000)
  g.update(point(70,4),route,start+17000)
  near(g.progress.along,90)
  assert.equal(g.updatedAt,start+2000)
  g.update(point(50,20,0,31),route,start+20000)
  assert.equal(g.updatedAt,start+20000)
  assert.equal(g.progress,undefined)
})
test('reference separate legs and overlapping paths', () => {
  const route = [0,100,800,950].map((m,i) => Object.assign(point(m,0), { segment:i<2 ? 0 : 1 }))
  const g = new Guidance()
  g.update(point(860,1),route,start+1000)
  assert.equal(g.progress.segmented,true)
  near(g.progress.along,60)
  near(g.progress.remaining,90)
  g.update(point(500,2),route,start+2000)
  assert.equal(g.progress,undefined)
  const folded = [0,100,0].map(m => point(m,0))
  const h = new Guidance()
  h.update(point(40,1),folded,start+1000)
  assert.equal(h.status,'在线路上')
  assert.equal(h.progress,undefined)
  h.update(point(95,2),folded,start+2000)
  near(h.progress.along,95)
  const split = [0,100,100,200].map((m,i) => Object.assign(point(m,0), { segment:i<2 ? 0 : 1 }))
  const j = new Guidance()
  j.update(point(99,1),split,start+1000)
  assert.equal(j.progress,undefined)
})
test('reference wraps across the antimeridian in both directions', () => {
  const route = [179.999,-179.999].map(lon => new Point(0,lon,start))
  for (const line of [route,[...route].reverse()]) {
    const g = new Guidance()
    g.update(new Point(0,180,start,4),line,start)
    near(g.progress.along,111.19508023)
    near(g.progress.remaining,111.19508023)
  }
})
test('GPX safety and segmented import', () => {
  const pts = parseGpx('<gpx><trk><trkseg><trkpt lat="0" lon="1"><ele>5</ele></trkpt></trkseg><trkseg><trkpt lon="2" lat="3"/></trkseg></trk></gpx>')
  assert.equal(pts[0].height,5)
  assert.equal(pts[1].segment,1)
  assert.throws(() => parseGpx('<!DOCTYPE gpx><gpx/>'))
  assert.throws(() => parseGpx('<gpx><trkpt lat="95" lon="20"/></gpx>'))
})
test('version 1 WGS84 envelope and segment sequence reset', () => {
  const pts = [point(0,1),point(4,4,22),point(600,600,11)]
  pts[2].segment = 1
  pts[2].reason = 'resume'
  const json = gunzipSync(gzipSync(encodeTrack({ id:'a', count:3 }, pts))).toString()
  const doc = JSON.parse(json)
  assert.equal(doc.coordinate_system,'WGS84')
  assert.equal(doc.schema_version,1)
  assert.equal(doc.segments[1].points[0].seq,0)
  assert.equal(doc.segments[0].points[1].altitude_m,22)
  assert.equal(decodeTrack('a',json)[2].reason,'resume')
  assert.throws(() => decodeTrack('b',json))
})

test('replay timing is invertible and holds at the summit', () => {
  const pts = Array.from({ length: 51 }, (_, i) => point(i*20, i*5, 500-Math.abs(25-i)*2))
  const replay = new ReplayPath(pts)
  near(replay.length,1000)
  near(replay.summit,0.5)
  near(replay.duration,10.15)
  near(replay.progress(replay.seconds(replay.summit)+0.7),0.5)
  for (let i=0;i<=100;i++) near(replay.progress(replay.seconds(i/100)),i/100)
})
test('replay excludes disconnected sections and their elevation step', () => {
  const pts = [point(0,1,2),point(100,20,2),point(900,250,500),point(1000,350,500)]
  pts[2].segment = pts[3].segment = 1
  const replay = new ReplayPath(pts)
  near(replay.length,200)
  near(replay.grade(0.49),0)
  near(replay.grade(0.51),0)
  assert.equal(replay.pose(0.51).segment,1)
})

test('public route removes private ends, timestamps and disconnected gaps', () => {
  const pts = [point(0,1,2), point(100,20,2), point(900,250,500), point(1000,350,500)]
  pts[2].segment = pts[3].segment = 1
  const path = new PublicationPath(pts,200,20,30)
  near(path.meters,150)
  const parts = path.geometry(4)
  assert.equal(parts.length,2)
  assert.equal(parts[0][0].length,2)
  near(parts[0][0][0],point(20,0).lon)
  near(parts[1][1][0],point(970,0).lon)
  assert.throws(()=>path.geometry(3))
  assert.throws(()=>new PublicationPath(pts,200,110,100).geometry(2048))
})

// Local integration isolates device storage only. Exercise Cloud.ets' actual snapshot writer,
// checked receipt, idempotent retry and restore path without configuring any external OSS service.
if (process.argv.includes('--local')) {
  const { execFileSync } = await import('node:child_process')
  const { randomUUID } = await import('node:crypto')
  const pid = execFileSync('lsof',['-nt','-iTCP:18291','-sTCP:LISTEN'],{encoding:'utf8'}).trim().split('\n')[0]
  assert.match(execFileSync('ps',['-p',pid,'-o','command='],{encoding:'utf8'}), /demo_server\.py --fixtures(?:\s|$)/)
  const protocol = src('../core/Protocol')
  const { Installation, otpBody, BUNDLE, decode } = await import('data:text/javascript;base64,' +
    Buffer.from(stripTypeScriptTypes(protocol)).toString('base64'))
  const setup = new Installation()
  setup.device_id = randomUUID()
  const root = 'http://127.0.0.1:18291/api/v1/'
  let token = ''
  async function wire(method,path,body,key = randomUUID()) {
    const headers = {'Content-Type':'application/json','X-Request-ID':randomUUID(),'Idempotency-Key':key}
    if (token) headers.Authorization = 'Bearer ' + token
    const res = await fetch(root + path, {method, headers, body, redirect:'error'})
    return decode(res.status, await res.text())
  }
  const target = '+8613800000001'
  const otp = JSON.parse(await wire('POST','otp/phone/request/',otpBody(setup,'phone',target)))
  const login = JSON.parse(await wire('POST','otp/phone/verify/',otpBody(setup,'phone',target,otp.otp_id,'135790')))
  assert.ok(login.access_token && login.user_id)
  token = login.access_token
  const owner = String(login.user_id)
  const api = { token, userId:owner, guest:false,
    put:(path,body,key)=>wire('PUT',path,body,key), get:path=>wire('GET',path) }
  const local = new Map()
  const session = { history:()=>Array.from(local.values()), save:h=>local.set(h.id,h), importRecord:h=>local.set(h.id,h) }
  const storage = src('Session').split('export function locationPoint')[0].replace(/^import .*$/gm,'')
  const isolated = source + '\n' + storage + '\n' +
    'const { api, session, util, fs } = globalThis.hikingTrackTest'
  globalThis.hikingTrackTest = {api, session, util:{generateRandomUUID:randomUUID}, fs:{accessSync:()=>false}}
  const {Hike, Mark, backup, restore} = await import('data:text/javascript;base64,' +
    Buffer.from(stripTypeScriptTypes(isolated)).toString('base64'))
  delete globalThis.hikingTrackTest
  const h = new Hike()
  let revision = 0
  try {
    await wire('POST','device/register/',JSON.stringify({
      bundle_id:BUNDLE,device_id:setup.device_id,platform:'harmonyos',app_version:'1.6.3'
    }))
    h.start = Date.now()-60000
    h.end = Date.now()
    h.active = 60000
    const mark = new Mark(new Point(27.46,114.15,h.start,4),0)
    mark.category = 'tent.fill'
    mark.title = '营地'
    mark.time = h.start + 1000
    h.marks.push(mark)
    session.save(h)
    await backup(h,[],'')
    revision = h.cloudRevision
    assert.equal(revision,1)
    h.cloudRevision=0
    await backup(h,[],'')
    assert.equal(h.cloudRevision,revision)
    h.review = { rating:5, notes:'test', reasons:['风景好'], access:[], conditions:[], photo_attachment_ids:[] }
    h.reviewPending = true
    await backup(h,[],'')
    revision = h.cloudRevision
    assert.equal(revision,2)
    const page = JSON.parse(await api.get('hiking/activities/?limit=100'))
    assert.ok(page.items.some(i=>i.activity_id===h.id))
    await assert.rejects(restore(h.id,''),/未覆盖/)
    local.clear()
    const restored = await restore(h.id,'')
    assert.equal(restored.cloudRevision,revision)
    assert.equal(restored.marks[0].title,mark.title)
    assert.equal(restored.marks[0].point.lat,mark.point.lat)
    assert.equal(restored.active,60000)
    assert.equal(restored.review.rating,5)
    console.log('PASS local login, snapshot, retry, review update, list, overwrite guard and restore with a waypoint; no OSS')
  } finally {
    try {
      if (revision) await wire('DELETE','hiking/activities/'+h.id+'/', JSON.stringify({base_revision:revision}))
    } finally {
      await wire('POST','auth/logout/','{}')
    }
  }
}
