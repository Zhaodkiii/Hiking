import { util } from '@kit.ArkTS'
import { zlib } from '@kit.BasicServicesKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { connection, http } from '@kit.NetworkKit'
import { image } from '@kit.ImageKit'
import { api } from '../core/Api'
import { Point } from './Track'
import { Hike, Mark, Shot, ReviewData, session } from './Session'

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const LIMIT = 64 * 1024 * 1024
const FILES = 'hiking/uploads/'
const ACTIVITIES = 'hiking/activities/'

interface Sample {
  seq: number
  time?: string
  lat: number
  lon: number
  altitude_m?: number
  horizontal_accuracy_m?: number
  vertical_accuracy_m?: number
  speed_mps?: number
  speed_accuracy_mps?: number
}

interface Segment {
  id: string
  start_reason: string
  points: Sample[]
}

interface Document {
  schema_version: number
  activity_id: string
  revision: number
  source: string
  coordinate_system: string
  segments: Segment[]
}

interface Upload {
  activity_id: string
  client_file_uuid: string
  purpose: string
  mime_type: string
  size_bytes: number
  sha256: string
  content_md5: string
  width?: number
  height?: number
}

interface Grant {
  state: string
  url: string
  headers: Record<string, string>
  upload_id: string
  file_id: string
  sha256: string
}

interface Waypoint {
  waypoint_id: string
  object_revision: number
  category: string
  geometry_kind: string
  name: string
  description?: string
  lon: number
  lat: number
  location_source: string
  observed_at?: string
  sequence: number
  distance_from_start_m?: number
}

interface Attachment {
  attachment_id: string
  file_id: string
  object_revision: number
  role: string
  waypoint_id?: string
  captured_at?: string
  sort_order: number
  segment_id?: string
  offset_mm?: number
}

interface Revision {
  review?: ReviewData
  snapshot_id: string
  base_revision: number
  status: string
  started_at: string
  ended_at: string
  active_s: number
  elapsed_s: number
  moving_s: number
  distance_m: number
  ascent_m?: number
  descent_m?: number
  stats_algorithm_version: string
  events_complete: boolean
  track_file_id?: string
  track_endpoints?: number[][]
  waypoint_ids: string[]
  attachment_ids: string[]
}

interface Shell {
  started_at: string
  activity_type: string
}

interface Snapshot {
  revision: Revision
  shell?: Shell
  waypoints: Waypoint[]
  attachments: Attachment[]
}

interface Receipt {
  activity_id: string
  snapshot_id: string
  server_revision: number
}

interface Remote extends Revision {
  activity_id: string
  activity_type: string
  server_revision: number
  waypoints: Waypoint[]
  attachments: Attachment[]
}

interface Download {
  file_id: string
  size: number
  url: string
  sha256: string
}

interface Links {
  files: Download[]
}

interface LinkRequest {
  activity_id: string
  server_revision: number
  file_ids: string[]
}

function check(ok: boolean): void {
  if (!ok) {
    throw new Error('文件或活动版本校验失败，已保留原记录')
  }
}

function account(owner: string): void {
  if (!owner || owner !== api.userId || api.guest || !api.token) {
    throw new Error('请先登录该活动对应的账号')
  }
}

function read(path: string): ArrayBuffer {
  const f = fs.openSync(path, fs.OpenMode.READ_ONLY)
  try {
    const count = fs.statSync(f.fd).size
    check(count > 0 && count <= LIMIT)
    const bytes = new ArrayBuffer(count)
    check(fs.readSync(f.fd, bytes) === count)
    return bytes
  } finally {
    fs.closeSync(f)
  }
}

function write(path: string, bytes: ArrayBuffer): void {
  const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
  try {
    check(fs.writeSync(f.fd, bytes) === bytes.byteLength)
    fs.fsyncSync(f.fd)
  } finally {
    fs.closeSync(f)
  }
}

// The Android and iOS clients both read gzipped schema 1, WGS84, segmented points.
export function encodeTrack(h: Hike, points: Point[]): string {
  check(points.length > 0 && points.length <= 500000 && points.length === h.count)
  const data: Document = {
    schema_version: 1, activity_id: h.id, revision: 1, source: 'phone_gps', coordinate_system: 'WGS84', segments: []
  }
  let last = -1
  for (const p of points) {
    if (last !== p.segment) {
      check(p.segment > last && data.segments.length < 4096)
      last = p.segment
      data.segments.push({ id: 'segment-' + last, start_reason: p.reason, points: [] })
    }
    const samples = data.segments[data.segments.length - 1].points
    samples.push({
      seq: samples.length, lat: p.lat, lon: p.lon, time: new Date(p.time).toISOString(), altitude_m: p.height,
      horizontal_accuracy_m: p.accuracy, vertical_accuracy_m: p.vertical, speed_mps: p.speed, speed_accuracy_mps: p.speedAccuracy
    })
  }
  return JSON.stringify(data)
}

export function decodeTrack(id: string, text: string): Point[] {
  const doc = JSON.parse(text) as Document
  check(doc.schema_version === 1 && doc.coordinate_system === 'WGS84' && doc.activity_id.toLowerCase() === id.toLowerCase() &&
    doc.segments.length <= 4096)
  const points: Point[] = []
  for (let i = 0; i < doc.segments.length; ++i) {
    const part = doc.segments[i]
    let previous = 0
    for (const sample of part.points) {
      const time = sample.time ? Date.parse(sample.time) : 0
      check(Number.isFinite(sample.lat) && Number.isFinite(sample.lon) && Math.abs(sample.lat) <= 90 &&
        Math.abs(sample.lon) <= 180 && time >= previous && points.length < 500000)
      previous = time
      const p = new Point(sample.lat, sample.lon, time, sample.horizontal_accuracy_m ?? 0)
      p.segment = i
      p.reason = part.start_reason
      p.height = sample.altitude_m ?? undefined
      p.vertical = sample.vertical_accuracy_m ?? undefined
      p.speed = sample.speed_mps ?? undefined
      p.speedAccuracy = sample.speed_accuracy_mps ?? undefined
      points.push(p)
    }
  }
  check(points.length > 0)
  return points
}

async function gzip(path: string, text: string): Promise<ArrayBuffer> {
  const data = new util.TextEncoder().encodeInto(text).buffer
  check(data.byteLength <= LIMIT * 3)
  const stream = await zlib.createGZip()
  await stream.gzopen(path, 'wb')
  try {
    check(await stream.gzwrite(data, data.byteLength) === data.byteLength)
  } finally {
    await stream.gzclose()
  }
  return read(path)
}

export async function extract(path: string, id: string, data: ArrayBuffer): Promise<Point[]> {
  const bytes = new Uint8Array(data)
  check(bytes[0] === 31 && bytes[1] === 139 && bytes.length > 18)
  const size = new DataView(data).getUint32(data.byteLength - 4, true)
  check(size > 0 && size <= LIMIT * 3)
  write(path, data)
  const stream = await zlib.createGZip()
  await stream.gzopen(path, 'rb')
  const raw = new ArrayBuffer(size)
  try {
    check(await stream.gzread(raw) === size && await stream.gzread(new ArrayBuffer(1)) === 0)
  } finally {
    await stream.gzclose()
  }
  return decodeTrack(id, util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(raw)))
}

export async function digest(name: string, data: ArrayBuffer): Promise<Uint8Array> {
  const md = cryptoFramework.createMd(name)
  await md.update({ data: new Uint8Array(data) })
  return (await md.digest()).data
}

export async function sha(data: ArrayBuffer): Promise<string> {
  const hash = await digest('SHA256', data)
  let hex = ''
  for (let i = 0; i < hash.length; ++i) {
    hex += hash[i].toString(16).padStart(2, '0')
  }
  return hex
}

function wifiAvailable(): boolean {
  try {
    const net = connection.getDefaultNetSync()
    const bearers = connection.getNetCapabilitiesSync(net).bearerTypes
    return !bearers.includes(connection.NetBearType.BEARER_CELLULAR) &&
      (bearers.includes(connection.NetBearType.BEARER_WIFI) || bearers.includes(connection.NetBearType.BEARER_ETHERNET))
  } catch {
    return false
  }
}

function checkNetwork(track: boolean): void {
  if (!track && session.sync.wifi && !wifiAvailable()) throw new Error('等待 Wi-Fi 后再上传照片')
}

async function upload(h: Hike, data: ArrayBuffer, fileKey: string, track: boolean): Promise<string> {
  checkNetwork(track)
  const body: Upload = {
    activity_id: h.id, client_file_uuid: fileKey, purpose: track ? 'activity_track' : 'activity_photo',
    mime_type: track ? 'application/gzip' : 'image/jpeg', size_bytes: data.byteLength, sha256: await sha(data),
    content_md5: new util.Base64Helper().encodeToStringSync(await digest('MD5', data))
  }
  if (!track) {
    const imageSource = image.createImageSource(data)
    try {
      const info = await imageSource.getImageInfo()
      body.width = info.size.width
      body.height = info.size.height
      body.mime_type = info.mimeType || 'image/jpeg'
    } finally {
      imageSource.release()
    }
  }
  account(h.owner)
  const grant = JSON.parse(await api.post(FILES, JSON.stringify(body))) as Grant
  account(h.owner)
  if (grant.state === 'ready') {
    check(UUID.test(grant.file_id))
    return grant.file_id
  }
  check(/^https:\/\/[^/@?#]+\//i.test(grant.url) && UUID.test(grant.upload_id))
  checkNetwork(track)
  const request = http.createHttp()
  const monitor = track ? -1 : setInterval(() => {
    if (h.owner !== api.userId || session.sync.wifi && !wifiAvailable()) request.destroy()
  }, 300)
  try {
    const result = await request.request(grant.url, {
      method: http.RequestMethod.PUT, header: grant.headers, extraData: data, readTimeout: 90000
    })
    check(result.responseCode >= 200 && result.responseCode < 300 ||
      result.responseCode === 409 && String(result.result).includes('FileAlreadyExists'))
  } finally {
    if (monitor >= 0) clearInterval(monitor)
    request.destroy()
  }
  account(h.owner)
  const receipt = JSON.parse(await api.post(FILES + grant.upload_id + '/complete/', '{}')) as Grant
  check(receipt.sha256 === body.sha256 && UUID.test(receipt.file_id))
  return receipt.file_id
}

const inFlight = new Map<string, Promise<void>>()

export async function backup(h: Hike, points: Point[], cache: string, since: number = 0): Promise<void> {
  const key = h.owner + '|' + h.id
  if (inFlight.has(key)) return inFlight.get(key)!
  const task = commit(h, points, cache, since)
  inFlight.set(key, task)
  try {
    await task
  } finally {
    inFlight.delete(key)
  }
}

// Re-evaluate ownership and explicit opt-in before each activity. Only activities begun after opt-in qualify.
export async function retryPending(cache: string): Promise<number> {
  const owner = api.userId
  const since = session.sync.since
  if (!since || !owner || !api.token || api.guest) return 0
  let count = 0
  for (const h of session.history()) {
    if (owner !== api.userId || since !== session.sync.since) break
    if (h.imported || h.owner !== owner || (h.cloudRevision && !h.reviewPending) || h.start < since) continue
    if (!h.cloudRevision && h.marks.some((m: Mark) => m.shots.length > 0)) checkNetwork(false)
    await backup(h, session.read(h), cache, since)
    ++count
  }
  return count
}

function markSynced(h: Hike, revision: number, review: string): void {
  const saved = session.history().find((a: Hike) => a.id === h.id)
  if (!saved) throw new Error('本机记录已删除')
  saved.cloudRevision = revision
  saved.reviewPending = (JSON.stringify(saved.review) ?? '') !== review
  session.save(saved)
  h.cloudRevision = revision
  h.reviewPending = saved.reviewPending
}

async function updateReview(h: Hike, since: number): Promise<void> {
  const url = ACTIVITIES + h.id + '/'
  const remote = JSON.parse(await api.get(url)) as Remote
  account(h.owner)
  check(remote.activity_id === h.id && !!h.review && remote.server_revision === h.cloudRevision &&
    remote.status === 'finished' && (!since || session.sync.since === since))
  // Reuse existing remote objects. No track, image, waypoint or user metadata is re-uploaded for an edit.
  const revision: Revision = {
    snapshot_id: util.generateRandomUUID(), base_revision: remote.server_revision,
    started_at: remote.started_at, ended_at: remote.ended_at, status: remote.status,
    elapsed_s: remote.elapsed_s, active_s: remote.active_s, moving_s: remote.moving_s,
    distance_m: remote.distance_m, stats_algorithm_version: remote.stats_algorithm_version,
    ascent_m: remote.ascent_m, descent_m: remote.descent_m, events_complete: false, track_file_id: remote.track_file_id,
    waypoint_ids: remote.waypoint_ids, attachment_ids: remote.attachment_ids, review: h.review
  }
  const snapshot: Snapshot = { revision: revision, waypoints: [], attachments: [] }
  const review = JSON.stringify(h.review)
  const receipt = JSON.parse(await api.put(url + 'snapshots/' + revision.snapshot_id + '/',
    JSON.stringify(snapshot), revision.snapshot_id)) as Receipt
  account(h.owner)
  check(receipt.activity_id === h.id && receipt.snapshot_id === revision.snapshot_id &&
    receipt.server_revision > remote.server_revision)
  markSynced(h, receipt.server_revision, review)
}

async function commit(h: Hike, points: Point[], cache: string, since: number): Promise<void> {
  account(h.owner)
  check(!h.imported && !!h.end && session.history().some((a: Hike) => a.id === h.id))
  if (h.cloudRevision > 0) {
    if (h.reviewPending) await updateReview(h, since)
    return
  }
  const revision: Revision = {
    snapshot_id: h.id, review: h.review, base_revision: 0, status: 'finished', started_at: new Date(h.start).toISOString(),
    ended_at: new Date(h.end).toISOString(), active_s: h.active / 1000, elapsed_s: (h.end - h.start) / 1000,
    moving_s: Math.min(h.totals.moving, h.active / 1000), distance_m: h.totals.meters,
    stats_algorithm_version: 'harmony-1', events_complete: false, waypoint_ids: [], attachment_ids: []
  }
  if (h.totals.elevated) {
    revision.ascent_m = Math.max(0, h.totals.ascent)
    revision.descent_m = Math.max(0, h.totals.descent)
  }
  if (points.length) {
    const path = cache + '/' + util.generateRandomUUID() + '.gz'
    try {
      const data = await gzip(path, encodeTrack(h, points))
      check(!since || session.sync.since === since)
      revision.track_file_id = await upload(h, data, h.id, true)
      const last = points[points.length - 1]
      revision.track_endpoints = [[points[0].lon, points[0].lat], [last.lon, last.lat]]
    } finally {
      if (fs.accessSync(path)) fs.unlinkSync(path)
    }
  }
  const snapshot: Snapshot = {
    revision: revision, shell: { started_at: revision.started_at, activity_type: h.activity },
    waypoints: [], attachments: []
  }
  for (const m of h.marks) {
    account(h.owner)
    const stamp = new Date(m.time).toISOString()
    snapshot.waypoints.push({
      waypoint_id: m.id, object_revision: 0, category: m.category, geometry_kind: 'point', name: m.title, description: m.note,
      lon: m.point.lon, lat: m.point.lat, location_source: 'recorded', observed_at: stamp,
      sequence: snapshot.waypoints.length, distance_from_start_m: m.offset
    })
    revision.waypoint_ids.push(m.id)
    for (let i = 0; i < m.shots.length; ++i) {
      check(!since || session.sync.since === since)
      const shot = m.shots[i]
      check(session.ownsPhoto(shot.path))
      const key = shot.path.slice(-40, -4)
      const id = await upload(h, read(shot.path), key, false)
      snapshot.attachments.push({
        attachment_id: id, file_id: id, object_revision: 0, role: 'waypoint_photo', waypoint_id: m.id,
        captured_at: new Date(shot.time).toISOString(), sort_order: i,
        segment_id: shot.segment !== undefined ? 'segment-' + shot.segment : undefined, offset_mm: shot.offset
      })
      revision.attachment_ids.push(id)
    }
  }
  account(h.owner)
  check(!since || session.sync.since === since)
  const receipt = JSON.parse(await api.put(ACTIVITIES + h.id + '/snapshots/' + revision.snapshot_id + '/',
    JSON.stringify(snapshot), revision.snapshot_id)) as Receipt
  account(h.owner)
  check(receipt.activity_id === h.id && receipt.snapshot_id === revision.snapshot_id && receipt.server_revision > 0)
  markSynced(h, receipt.server_revision, JSON.stringify(revision.review) ?? '')
}

async function download(file: Download): Promise<ArrayBuffer> {
  check(file.size > 0 && file.size <= LIMIT && /^https:\/\/[^/@?#]+\//i.test(file.url))
  const req = http.createHttp()
  try {
    const response = await req.request(file.url, {
      expectDataType: http.HttpDataType.ARRAY_BUFFER, maxLimit: file.size, readTimeout: 90000
    })
    const data = response.result as ArrayBuffer
    check(response.responseCode === 200 && data.byteLength === file.size && await sha(data) === file.sha256)
    return data
  } finally {
    req.destroy()
  }
}

export async function restore(id: string, cache: string): Promise<Hike> {
  const owner = api.userId
  account(owner)
  check(UUID.test(id))
  if (session.history().some((h: Hike) => h.id === id)) {
    throw new Error('本机已有这条活动，未覆盖')
  }
  const d = JSON.parse(await api.get(ACTIVITIES + id + '/')) as Remote
  account(owner)
  check(d.activity_id === id && d.status === 'finished' && d.server_revision > 0)
  const h = new Hike()
  h.id = id
  h.start = Date.parse(d.started_at)
  h.end = Date.parse(d.ended_at)
  h.checkpoint = h.end
  h.active = d.active_s * 1000
  h.activity = d.activity_type
  h.review = d.review ?? undefined
  h.cloudRevision = d.server_revision
  h.totals.meters = d.distance_m
  h.totals.moving = d.moving_s ?? 0
  h.totals.ascent = d.ascent_m ?? 0
  h.totals.descent = d.descent_m ?? 0
  h.totals.elevated = typeof d.ascent_m === 'number'
  const ids = d.attachments.map((a: Attachment) => a.file_id)
  if (d.track_file_id) ids.unshift(d.track_file_id)
  const files = new Map<string, string>()
  const temporary = cache + '/' + util.generateRandomUUID() + '.gz'
  let saved = false
  let points: Point[] = []
  try {
    const distinctIds = Array.from(new Set<string>(ids))
    for (let i = 0; i < distinctIds.length; i += 50) {
      const request: LinkRequest = { activity_id: id, server_revision: d.server_revision, file_ids: distinctIds.slice(i, i + 50) }
      account(owner)
      const links = JSON.parse(await api.post('hiking/file-links/', JSON.stringify(request))) as Links
      for (const link of links.files) {
        check(request.file_ids.includes(link.file_id))
        account(owner)
        const data = await download(link)
        account(owner)
        if (link.file_id === d.track_file_id) {
          points = await extract(temporary, id, data)
        } else {
          const path = session.newAlbumPath()
          files.set(link.file_id, path)
          write(path, data)
        }
      }
    }
    check(!d.track_file_id || points.length > 0)
    for (const w of d.waypoints) {
      const time = w.observed_at ? Date.parse(w.observed_at) : h.start
      const m = new Mark(new Point(w.lat, w.lon, time), w.distance_from_start_m ?? 0)
      m.id = w.waypoint_id
      m.time = time
      m.title = w.name
      m.note = w.description ?? ''
      m.category = w.category
      h.marks.push(m)
    }
    for (const a of d.attachments.sort((a: Attachment, b: Attachment) => a.sort_order - b.sort_order)) {
      const path = files.get(a.file_id)
      if (!path) throw new Error('缺少活动照片')
      const mark = h.marks.find((m: Mark) => m.id === a.waypoint_id)
      if (mark) {
        const shot = new Shot(path)
        shot.time = a.captured_at ? Date.parse(a.captured_at) : mark.time
        if (a.segment_id && a.offset_mm !== undefined) {
          shot.segment = Number(a.segment_id.replace('segment-', ''))
          shot.offset = a.offset_mm
        }
        mark.shots.push(shot)
      } else {
        h.album.push(path)
      }
    }
    account(owner)
    session.importRecord(h, points)
    saved = true
    return h
  } finally {
    if (fs.accessSync(temporary)) fs.unlinkSync(temporary)
    if (!saved) {
      files.forEach((path: string) => {
        if (fs.accessSync(path)) fs.unlinkSync(path)
      })
    }
  }
}
