import type { Look } from '../profile/Character'
// Public Django catalogue. Geometry is WGS84 [longitude, latitude, ...] throughout.
export type Navigate = (route: string, id: string) => void

export interface Page<T> {
  items: T[]
  next_cursor?: string
  destinations?: Place[]
  clusters?: Cluster[]
}
export interface Region {
  region_code: string
  name: string
}
export interface Landmark {
  name: string
  description?: string
  lat?: number
  lon?: number
  photo_url?: string
}
export interface Update {
  date: string
  title: string
  body?: string
}
export interface Guide {
  highest_elevation_m?: number
  photos?: string[]
  transport?: string
  season?: string
  sights?: Landmark[]
  services?: Landmark[]
  best_months?: number[]
  updates?: Update[]
}
export interface Place extends Region {
  id: string
  center_lon?: number
  center_lat?: number
  summary?: string
  published_route_count?: number
  cover_photo_url?: string
  guide?: Guide
  quality?: string
  boundary_object?: Descriptor
  boundary_revision?: number
  forecast_available?: boolean
  room_id?: string
}
export interface Cluster {
  lat: number
  lon: number
  routes: number
  places: number
}
export interface Geometry {
  type: string
  coordinates: number[][][] | number[][]
}
export interface Descriptor {
  size: number
  sha256: string
}
export interface Sample {
  distance_m: number
  altitude_m: number
}
export interface Photo {
  file_id: string
  thumbnail_file_id: string
}
export interface Waypoint extends Landmark {
  category?: string
  id: string
  photos?: Photo[]
}
export interface Trail {
  id: string
  title: string
  destination_id?: string
  destination_name?: string
  version_id: string
  version_no: number
  coverage?: string
  difficulty?: string
  route_type?: string
  distance_m: number
  ascent_m?: number
  estimated_duration_s?: number
  demo?: boolean
  description?: string
  geometry?: Geometry
  geometry_object?: Descriptor
  waypoints?: Waypoint[]
  elevation_profile?: Sample[][]
  photos?: Photo[]
}
export interface Hour {
  time: string
  temperature: number
  code: number
  rain_percent?: number
  wind_ms?: number
}
export interface Day {
  date: string
  sunrise: string
  sunset: string
  high: number
  low: number
  code: number
  hours?: Hour[]
  current?: Hour
}
export interface Team {
  id: string
  title: string
  meet_at?: string
  starts_at: string
  max_participants?: number
  joined_count?: number
}
export class Point {
  lat: number
  lon: number
  constructor(lat: number, lon: number) {
    this.lat = lat
    this.lon = lon
  }
}
export class Pin {
  browseCount:number = 0
  id: string
  label: string
  point: Point
  color: string
  avatar: string
  style: number = -1
  outfit?: Look
  members: string[] = []
  expires: number = 0
  mine: boolean = false
  constructor(id: string, label: string, point: Point, color: string = '#174D39', avatar: string = '') {
    this.id = id
    this.point = point
    this.label = label
    this.color = color
    this.avatar = avatar
  }
}
// Selection always resolves IDs against the latest visibility-checked snapshot.
export function clusterVisitors(source: Pin[], frame:Frame): Pin[] {
  const groups:Pin[] = []
  const scale = frame.scale()
  for (const pin of source) {
    const group = groups.find((row:Pin) =>
      Math.abs(projectX(row.point.lon)-projectX(pin.point.lon))*scale < 46 &&
      Math.abs(projectY(row.point.lat)-projectY(pin.point.lat))*scale < 52)
    if (group) {
      group.members.push(pin.id)
    } else {
      const first = new Pin(pin.id,pin.label,pin.point,pin.color,pin.avatar)
      first.mine = pin.mine
      first.style = pin.style
      first.outfit = pin.outfit
      first.members = [pin.id]
      groups.push(first)
    }
  }
  return groups
}
export class Stroke {
  points: Point[]
  color: string
  constructor(points: Point[], color: string = '#174D39') {
    this.points = points
    this.color = color
  }
}
export function valid(lat?: number, lon?: number): boolean {
  return typeof lat === 'number' && typeof lon === 'number' && Math.abs(lat) <= 90 && Math.abs(lon) <= 180
}
export function centerOf(place: Place): Point | undefined {
  if (!valid(place.center_lat, place.center_lon)) return undefined
  return new Point(place.center_lat!, place.center_lon!)
}
export function decodeLines(g: Geometry): Point[][] {
  if (g.type !== 'MultiLineString' && g.type !== 'LineString') throw new Error('无效的轨迹')
  const lines: number[][][] = g.type === 'LineString' ? [g.coordinates as number[][]] : g.coordinates as number[][][]
  if (lines.length === 0) throw new Error('轨迹为空')
  return lines.map((line: number[][]): Point[] => {
    if (line.length < 2 || !line.some((p: number[]) => p[0] !== line[0][0] || p[1] !== line[0][1])) {
      throw new Error('轨迹点不足')
    }
    return line.map((p: number[]): Point => {
      if (!valid(p[1], p[0])) throw new Error('轨迹点无效')
      return new Point(p[1], p[0])
    })
  })
}
export function segments(route: Trail): Point[][] {
  try {
    if (route.geometry) return decodeLines(route.geometry)
  } catch (_) {}
  return []
}
export function tint(i: number): string {
  return ['#FF9229', '#2FC750', '#0089FF', '#5956D6', '#FF2D55', '#30B0C7'][i % 6]
}
export function paths(routes: Trail[], detail: boolean = false): Stroke[] {
  const strokes: Stroke[] = []
  routes.forEach((t: Trail, i: number) => {
    segments(t).forEach((line: Point[]) => strokes.push(new Stroke(line, detail ? '#1D4836' : tint(i))))
  })
  return strokes
}
export function clamp(x: number, low: number, high: number): number {
  return Math.max(low, Math.min(x, high))
}
export function projectX(lon: number): number {
  return (lon + 180) / 360
}
export function projectY(lat: number): number {
  const angle = clamp(lat, -85.05112878, 85.05112878) * Math.PI / 180
  return (1 - Math.asinh(Math.tan(angle)) / Math.PI) / 2
}
export function latitude(y: number): number {
  return Math.atan(Math.sinh((1 - 2 * y) * Math.PI)) * 180 / Math.PI
}
export class Frame extends Point {
  zoom: number
  constructor(lat: number = 35, lon: number = 104, zoom: number = 3) {
    super(lat, lon)
    this.zoom = zoom
  }
  scale(): number {
    return 256 * Math.pow(2, this.zoom)
  }
  shift(x: number, y: number): Frame {
    return new Frame(latitude(clamp(projectY(this.lat) - y / this.scale(), 0, 1)),
      clamp(this.lon - x * 360 / this.scale(), -180, 180), this.zoom)
  }
  query(width: number, height: number): string {
    const span = width * 180 / this.scale()
    const step = height / (2 * this.scale())
    const y = projectY(this.lat)
    return 'west=' + Math.floor(1000 * Math.max(-180, this.lon - span)) +
      '&east=' + Math.ceil(1000 * Math.min(180, this.lon + span)) +
      '&north=' + Math.ceil(1000 * latitude(y - step)) +
      '&south=' + Math.floor(1000 * latitude(y + step))
  }
}
export function fit(lines: Stroke[], point?: Point, w: number = 300, h: number = 166): Frame {
  let north = 1
  let south = 0
  let west = 1
  let east = 0
  lines.forEach((line: Stroke) => {
    line.points.forEach((p: Point) => {
      const x = projectX(p.lon)
      const y = projectY(p.lat)
      north = Math.min(north, y)
      south = Math.max(south, y)
      west = Math.min(west, x)
      east = Math.max(east, x)
    })
  })
  if (east < west) return point ? new Frame(point.lat, point.lon, 13) : new Frame()
  return new Frame(latitude((north + south) / 2), (east + west) * 180 - 180,
    clamp(Math.log2(Math.min(w / (east - west), h / (south - north)) / 256), 2, 17))
}
export function distance(t: Trail): string {
  return (t.distance_m / 1000).toFixed(1)
}
export function duration(seconds?: number): string {
  if (!seconds) return '—'
  const m = Math.round(seconds / 60)
  return (m >= 60 ? Math.floor(m / 60) + ' 小时 ' : '') + (m % 60 ? m % 60 + ' 分钟' : '')
}
export function level(t: Trail): string {
  if (t.difficulty === 'easy') return '简单'
  if (t.difficulty === 'moderate') return '中等'
  if (t.difficulty === 'hard') return '困难'
  if (t.difficulty === 'expert') return '高强度'
  return t.difficulty ?? ''
}
export function styleName(t: Trail): string {
  return t.route_type === 'loop' ? '环线' : t.route_type === 'point_to_point' ? '穿越' : '往返'
}
export function release(start: number, value: number, speed: number, max: number, preview: number): number {
  if (speed >= 1400 && start - value >= 24) return 0
  if (speed <= -1400 && value - start >= 24) return max
  const projected = value - speed * 0.17
  const nearest = projected >= (preview + max) / 2 ? max : projected > preview / 2 ? preview : 0
  if (start < preview && value < preview) return Math.min(preview, nearest)
  if (start > preview && value > preview) return Math.max(preview, nearest)
  return nearest
}

export interface Boundary {
  type: string
  coordinates: number[][][] | number[][][][]
}
export function contains(boundary: Boundary, point: Point): boolean {
  if (!valid(point.lat, point.lon) || !['Polygon', 'MultiPolygon'].includes(boundary.type)) return false
  const polygons: number[][][][] = boundary.type === 'Polygon' ? [boundary.coordinates as number[][][]] :
    boundary.coordinates as number[][][][]
  return polygons.some((rings: number[][][]) => {
    let inside = false
    for (let r = 0; r < rings.length; r++) {
      const ring = rings[r]
      if (ring.length < 4 || ring[0][0] !== ring[ring.length - 1][0] || ring[0][1] !== ring[ring.length - 1][1]) return false
      for (let i = 1; i < ring.length; i++) {
        const a = ring[i - 1]
        const b = ring[i]
        if (!valid(a[1], a[0]) || !valid(b[1], b[0])) return false
        if ((a[1] > point.lat) !== (b[1] > point.lat) &&
          point.lon < (b[0] - a[0]) * (point.lat - a[1]) / (b[1] - a[1]) + a[0]) inside = !inside
      }
    }
    return inside
  })
}


// Keep gaps between disconnected track segments. Only visible chart runs
// participate in peak and nearest-distance selection, matching iOS Charts.
export function sampleAt(profile:Sample[][], meters?:number):Sample|undefined {
  let chosen:Sample|undefined = undefined
  for (const run of profile) {
    if (run.length < 2) continue
    for (const s of run) {
      if (!Number.isFinite(s.distance_m) || !Number.isFinite(s.altitude_m)) continue
      if (!chosen || (meters === undefined ? s.altitude_m > chosen.altitude_m :
        Math.abs(s.distance_m-meters) < Math.abs(chosen.distance_m-meters))) chosen = s
    }
  }
  return chosen
}

export function placePhotos(place:Place):string[] {
  const urls = [place.cover_photo_url || ''].concat(place.guide?.photos ?? [])
  return urls.filter((url:string,index:number) => url.startsWith('https://') && urls.indexOf(url) === index)
}
