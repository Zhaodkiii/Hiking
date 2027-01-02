import { fileIo as fs } from '@kit.CoreFileKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { http } from '@kit.NetworkKit'
import { util } from '@kit.ArkTS'
import { api } from '../core/Api'
import { Boundary, Descriptor, Geometry, Page, Photo, Place, Trail, Waypoint, decodeLines, valid } from './Models'

interface Grant extends Descriptor {
  url: string
  destination_id?: string
  version_id?: string
  file_id?: string
}
interface Asset extends Descriptor {
  file_id: string
  role: string
  required: boolean
}
interface Bundle {
  schema_version: number
  version_id: string
  route_id: string
  version_no: number
  route: Trail
  total_bytes: number
  files: Asset[]
}
interface Landmarks {
  route_id: string
  version_no: number
  photos?: Photo[]
  waypoints: Waypoint[]
}
interface FileLinks { files: Grant[] }
interface FileRequest { file_ids: string[] }
interface VersionRequest { version_ids: string[] }
interface Visibility { visible_version_ids: string[] }
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

function ensure(ok: boolean): void {
  if (!ok) throw new Error('线路文件与版本不符，请重新下载')
}
async function verify(bytes: ArrayBuffer, spec: Descriptor): Promise<void> {
  ensure(bytes.byteLength === spec.size)
  const md = cryptoFramework.createMd('SHA256')
  await md.update({ data: new Uint8Array(bytes) })
  const result = (await md.digest()).data
  let hex = ''
  for (let i = 0; i < result.length; i++) hex += result[i].toString(16).padStart(2, '0')
  ensure(hex === spec.sha256)
}
function decode(bytes: ArrayBuffer): string {
  return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes))
}
// Signed storage links are short-lived. Do not pass app credentials to the object store.
async function fetchBytes(grant: Grant, expected: Descriptor): Promise<ArrayBuffer> {
  ensure(grant.size > 0 && grant.size <= 64 * 1024 * 1024 && grant.size === expected.size &&
    grant.sha256 === expected.sha256 && /^https:\/\/[^/@?#]+\//i.test(grant.url))
  const request = http.createHttp()
  try {
    const response = await request.request(grant.url, {
      header: { 'Accept-Encoding': 'identity' }, usingCache: false,
      expectDataType: http.HttpDataType.ARRAY_BUFFER, maxLimit: grant.size, readTimeout: 30000
    })
    ensure(response.responseCode === 200 && response.result instanceof ArrayBuffer)
    const bytes = response.result as ArrayBuffer
    await verify(bytes, expected)
    return bytes
  } finally { request.destroy() }
}

export async function boundaryFor(p: Place): Promise<Boundary> {
  if (!p.boundary_object || p.quality !== 'verified' || p.boundary_object.size > 2000000) {
    throw new Error('当前地点暂无已核验边界')
  }
  const links = JSON.parse(await api.post('hiking/geometry-links/',
    JSON.stringify({ destination_ids: [p.id] }))) as Page<Grant>
  const grant = links.items.find((g: Grant) => g.destination_id === p.id)
  if (!grant) throw new Error('地点边界已更新')
  return JSON.parse(decode(await fetchBytes(grant, p.boundary_object))) as Boundary
}
export async function fullTrack(t: Trail): Promise<Geometry> {
  if (t.demo) throw new Error('示意线路，不可用于实地参考')
  return displayGeometry(t)
}

// Demo versions may render verified geometry, never use them for navigation.
export async function displayGeometry(t: Trail): Promise<Geometry> {
  if (!t.geometry_object || t.geometry_object.size > 2000000) throw new Error('缺少完整轨迹')
  const req: VersionRequest = { version_ids: [t.version_id] }
  const links = JSON.parse(await api.post('hiking/geometry-links/', JSON.stringify(req))) as Page<Grant>
  const link = links.items.find((g: Grant) => g.version_id === t.version_id)
  if (!link) throw new Error('线路已更新，请重新加载')
  const g = JSON.parse(decode(await fetchBytes(link, t.geometry_object))) as Geometry
  decodeLines(g)
  return g
}

let root: string = ''
const pending = new Set<string>()
export function openCatalog(filesDir: string): void {
  root = filesDir + '/hiking-routes-' + encodeURIComponent(api.baseUrl)
  if (!fs.accessSync(root)) fs.mkdirSync(root, true)
}
function pathOf(version: string): string {
  ensure(root.length > 0 && UUID.test(version))
  return root + '/' + version
}
function read(path: string, size: number): ArrayBuffer {
  ensure(fs.statSync(path).size === size)
  const bytes = new ArrayBuffer(size)
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY)
  try { ensure(fs.readSync(file.fd, bytes) === size) } finally { fs.closeSync(file) }
  return bytes
}
function atomicWrite(path: string, bytes: ArrayBuffer): void {
  const tmp = path + '.part'
  const file = fs.openSync(tmp, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
  try { ensure(fs.writeSync(file.fd, bytes) === bytes.byteLength) } finally { fs.closeSync(file) }
  fs.renameSync(tmp, path)
}
function validate(doc: Bundle, t: Trail): Asset[] {
  ensure(!t.demo && !doc.route.demo && doc.schema_version === 1 && UUID.test(t.id) && UUID.test(t.version_id))
  ensure(doc.route_id === t.id && doc.version_id === t.version_id && doc.version_no === t.version_no)
  ensure(doc.route.id === t.id && doc.route.version_id === t.version_id && doc.route.version_no === t.version_no)
  const seen = new Set<string>()
  let total = 0
  ensure(doc.files.length >= 2 && doc.files.length <= 2002)
  doc.files.forEach((a: Asset) => {
    ensure(UUID.test(a.file_id) && !seen.has(a.file_id) && /^[a-f0-9]{64}$/.test(a.sha256))
    ensure(['track', 'waypoints', 'thumbnail', 'photo'].includes(a.role) && a.required === (a.role !== 'photo'))
    ensure(Number.isInteger(a.size) && a.size > 0 && a.size <= 64 * 1024 * 1024)
    if (a.role === 'track') ensure(a.size <= 2000000)
    if (a.role === 'waypoints') ensure(a.size <= 24 * 1024 * 1024)
    seen.add(a.file_id)
    total += a.size
  })
  ensure(total === doc.total_bytes && total <= 8 * 1024 * 1024 * 1024)
  ensure(doc.files.filter((a: Asset) => a.role === 'track').length === 1)
  ensure(doc.files.filter((a: Asset) => a.role === 'waypoints').length === 1)
  return doc.files.filter((a: Asset) => a.required)
}
async function readBundle(dir: string, t: Trail): Promise<Trail> {
  const doc = JSON.parse(fs.readTextSync(dir + '/manifest')) as Bundle
  const required = validate(doc, t)
  for (let i = 0; i < required.length; i++) {
    const item = required[i]
    const bytes = read(dir + '/' + item.file_id, item.size)
    await verify(bytes, item)
    if (item.role === 'track') {
      doc.route.geometry = JSON.parse(decode(bytes)) as Geometry
      decodeLines(doc.route.geometry!)
    } else if (item.role === 'waypoints') {
      const data = JSON.parse(decode(bytes)) as Landmarks
      ensure(data.route_id === t.id && data.version_no === t.version_no)
      ensure(data.waypoints.every((p: Waypoint) => valid(p.lat, p.lon)))
      doc.route.waypoints = data.waypoints
      doc.route.photos = data.photos ?? []
    }
  }
  return doc.route
}
export function downloaded(): Trail[] {
  const result: Trail[] = []
  if (!root) return result
  fs.listFileSync(root).filter((version: string) => UUID.test(version)).forEach((version: string) => {
    try {
      const doc = JSON.parse(fs.readTextSync(pathOf(version) + '/manifest')) as Bundle
      if (doc.version_id !== version) return
      validate(doc, doc.route)
      result.push(doc.route)
    } catch (_) {}
  })
  return result
}
export function installed(t: Trail): boolean {
  return root.length > 0 && UUID.test(t.version_id) && fs.accessSync(pathOf(t.version_id) + '/manifest')
}
export async function offlineRoute(t: Trail): Promise<Trail> {
  const dir = pathOf(t.version_id)
  const request: VersionRequest = { version_ids: [t.version_id] }
  let response: Visibility | undefined = undefined
  try {
    response = JSON.parse(await api.post('hiking/resource-changes/', JSON.stringify(request))) as Visibility
  } catch (_) {}
  if (response && !response.visible_version_ids.includes(t.version_id)) {
    atomicWrite(dir + '/hidden', new ArrayBuffer(1))
  } else if (response && fs.accessSync(dir + '/hidden')) {
    fs.unlinkSync(dir + '/hidden')
  }
  if (fs.accessSync(dir + '/hidden')) throw new Error('线路已下架')
  return readBundle(dir, t)
}
export async function referenceRoute(routeId: string): Promise<Trail> {
  ensure(UUID.test(routeId))
  const saved = downloaded().find((t: Trail) => t.version_id === routeId)
  if (saved) return offlineRoute(saved)
  const t = JSON.parse(await api.get('hiking/routes/' + routeId + '/')) as Trail
  ensure(t.id === routeId)
  t.geometry = await fullTrack(t)
  return t
}
export function removeBundle(t: Trail): void {
  if (!pending.has(t.version_id)) fs.rmdirSync(pathOf(t.version_id))
}
export async function install(t: Trail, progress: (value: number) => void): Promise<Trail> {
  if (installed(t)) return offlineRoute(t)
  ensure(!t.demo && !pending.has(t.version_id))
  const target = pathOf(t.version_id)
  const tmp = target + '.staging'
  pending.add(t.version_id)
  try {
    const link = JSON.parse(await api.get('hiking/routes/' + t.id + '/versions/' + t.version_no +
      '/offline-manifest/')) as Grant
    ensure(link.version_id === t.version_id && link.size <= 24 * 1024 * 1024)
    const bytes = await fetchBytes(link, link)
    const doc = JSON.parse(decode(bytes)) as Bundle
    const required = validate(doc, t)
    if (!fs.accessSync(tmp)) fs.mkdirSync(tmp)
    atomicWrite(tmp + '/manifest', bytes)
    let ready = 0
    const total = required.reduce((sum: number, a: Asset) => sum + a.size, 0)
    for (let i = 0; i < required.length; i += 20) {
      const missing: Asset[] = []
      const batch = required.slice(i, i + 20)
      for (let j = 0; j < batch.length; j++) {
        const a = batch[j]
        try {
          await verify(read(tmp + '/' + a.file_id, a.size), a)
          ready += a.size
          progress(ready / total)
        } catch (_) { missing.push(a) }
      }
      if (!missing.length) continue
      const req: FileRequest = { file_ids: missing.map((a: Asset) => a.file_id) }
      const grants = JSON.parse(await api.post('hiking/route-versions/' + t.version_id +
        '/file-links/', JSON.stringify(req))) as FileLinks
      for (let j = 0; j < missing.length; j++) {
        const asset = missing[j]
        const grant = grants.files.find((g: Grant) => g.file_id === asset.file_id)
        if (!grant) throw new Error('无法获取离线文件')
        atomicWrite(tmp + '/' + asset.file_id, await fetchBytes(grant, asset))
        ready += asset.size
        progress(ready / total)
      }
    }
    const result = await readBundle(tmp, t)
    fs.renameSync(tmp, target)
    return result
  } finally { pending.delete(t.version_id) }
}
function marksPath(): string {
  ensure(root.length > 0)
  return root + '/places-' + encodeURIComponent(String(api.userId || 'guest')) + '.json'
}
export function bookmarks(): Place[] {
  try { return JSON.parse(fs.readTextSync(marksPath())) as Place[] } catch (_) { return [] }
}
export function togglePlace(p: Place): boolean {
  const old = bookmarks()
  const updated = old.filter((item: Place) => item.id !== p.id)
  const added = old.length === updated.length
  if (added) updated.unshift({ id: p.id, name: p.name, region_code: p.region_code })
  atomicWrite(marksPath(), new util.TextEncoder().encodeInto(JSON.stringify(updated)).buffer as ArrayBuffer)
  return added
}
