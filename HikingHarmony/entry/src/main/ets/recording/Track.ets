// Coordinates remain WGS84. The timestamp is the fix time, not the callback time.
export class Point {
  lat: number
  lon: number
  time: number
  accuracy: number
  height?: number
  vertical?: number
  speed?: number
  speedAccuracy?: number
  segment: number = 0
  reason: string = 'start'

  constructor(lat: number, lon: number, time: number, accuracy: number = 0) {
    this.lat = lat
    this.lon = lon
    this.time = time
    this.accuracy = accuracy
  }
}

export class Totals {
  meters: number = 0
  moving: number = 0
  ascent: number = 0
  descent: number = 0
  elevated: boolean = false
}

// Same thresholds as HikingMapSurface.gpsStatus. These describe the last
// observed fix, independently of whether the distance filter kept it.
export function fixStatus(fix: Point | undefined, now: number): string {
  if (!fix || !(fix.accuracy >= 0)) return '等待定位'
  if (now - fix.time > 30000) return '上次定位'
  return fix.accuracy > 50 ? '定位较弱' : 'GPS'
}

export function compactDistance(meters: number): string {
  return meters < 1000 ? String(Math.round(meters)) : (meters / 1000).toFixed(2)
}

const DEG = Math.PI / 180
const R = 6371008.8

export function distance(a: Point, b: Point): number {
  const x = Math.sin((a.lat - b.lat) * DEG / 2)
  const y = Math.sin((a.lon - b.lon) * DEG / 2)
  return 2 * R * Math.asin(Math.sqrt(Math.min(1, x * x +
    Math.cos(a.lat * DEG) * Math.cos(b.lat * DEG) * y * y)))
}

function elapsed(a: Point, b: Point): number {
  return (a.time - b.time) / 1000
}

function elevation(p: Point): number | undefined {
  const accuracy = p.vertical ?? -1
  return accuracy >= 0 && accuracy <= 15 && Number.isFinite(p.height) ? p.height : undefined
}

function conflict(p: Point, meters: number, rate: number): boolean {
  const v = p.speed ?? -1
  return v >= 0 && meters >= 4 && rate > Math.max(4, v + Math.max(2, (p.speedAccuracy ?? 0) * 2))
}

// Same reversal threshold, three-point smoothing and provisional tail as HikingHeightAccumulator.
class Heights {
  private older?: number
  private prior?: number
  private peak: number = 0
  private direction: number = 0
  private tail: number = 0
  private smooth: number = 0
  dense: number = 0

  add(p: Point, dt: number, totals: Totals): void {
    this.dense = Math.min(30, Math.max(0, this.dense + (dt >= 0.5 && dt <= 1.5 ? 1 : -3)))
    const value = elevation(p)
    if (value !== undefined) {
      totals.elevated = true
    }
    const prev = this.prior
    const before = this.older
    this.prior = value
    if (value === undefined || prev === undefined || dt > 120 ||
      (dt > 0 && dt <= 30 && Math.abs(value - prev) >= Math.max(12, dt * 0.8))) {
      this.older = undefined
      this.peak = value ?? 0
      this.direction = 0
      this.tail = 0
      this.smooth = 0
      return
    }
    this.older = prev
    totals.ascent -= Math.max(0, this.tail)
    totals.descent -= Math.max(0, -this.tail)
    this.tail = 0
    if (before !== undefined) {
      const smooth = dt >= 0.5 && dt <= 1.5 && Math.abs(value - 2 * prev + before) <= 0.05
      this.smooth = Math.min(60, Math.max(0, this.smooth + (smooth ? 1 : -3)))
      const filtered = Math.abs(prev - before) <= 1 && Math.abs(value - prev) <= 1 ? prev :
        Math.min(Math.max(before, value), Math.max(prev, Math.min(before, value)))
      const delta = filtered - this.peak
      if (Math.abs(delta) >= (this.smooth >= 15 ? 0.5 : 2.5) || delta * this.direction > 0) {
        totals.ascent += Math.max(0, delta)
        totals.descent += Math.max(0, -delta)
        this.direction = delta > 0 ? 1 : -1
        this.peak = filtered
      }
    }
    const tail = value - this.peak
    if ((before === undefined && Math.abs(tail) >= 3) || (tail * this.direction > 0 && Math.abs(tail) <= 3)) {
      this.tail = tail
      totals.ascent += Math.max(0, tail)
      totals.descent += Math.max(0, -tail)
    }
  }
}

class Drift {
  private center?: Point
  private samples: Point[] = []

  suppress(p: Point): boolean {
    if ((p.speed ?? -1) >= 0.15) {
      this.samples = []
      this.center = undefined
      return false
    }
    if (this.center) {
      if (distance(this.center, p) <= 32) {
        return true
      }
      this.center = undefined
      this.samples = []
    }
    if (this.samples.length && Math.abs((this.samples[this.samples.length - 1].height ?? 0) - (p.height ?? 0)) > 10) {
      this.samples = []
    }
    if (this.samples.length === 12) {
      this.samples.shift()
    }
    this.samples.push(p)
    const first = this.samples[0]
    if (this.samples.length < 4 || elapsed(p, first) < 12) {
      return false
    }
    let path = 0
    let radius = 0
    let poor = true
    let flat = true
    for (let i = 0; i < this.samples.length; ++i) {
      const q = this.samples[i]
      radius = Math.max(radius, distance(q, first))
      path += i > 0 ? distance(q, this.samples[i - 1]) : 0
      poor = poor && (q.accuracy > 10 || q.speed !== undefined)
      flat = flat && q.height !== undefined && first.height !== undefined && Math.abs(q.height - first.height) <= 0.2
    }
    if (radius <= 32 && path >= Math.max(15, radius * 2.2) && distance(p, first) <= path * 0.3 &&
      (poor || (flat && elapsed(p, first) >= 30 && radius >= 6))) {
      this.center = first
      return true
    }
    return false
  }
}

// One instance per active interval. The totals object survives pause/resume, the anchor does not.
export class TrackEngine {
  private start: number
  private index: number
  private reason: string
  private totals: Totals
  private seen: number = -1
  private trusted: number = 0
  private heights: Heights = new Heights()
  private previous?: Point
  private earlier?: Point
  private drift: Drift = new Drift()
  private corner?: Point
  private fast: Point[] = []
  private confirmed: boolean = false

  constructor(start: number, totals: Totals, index: number = 0) {
    this.start = start
    this.totals = totals
    this.index = index
    this.reason = index > 0 ? 'resume' : 'start'
  }

  private accept(p: Point, out: Point[], split: boolean = false): void {
    if (split) {
      ++this.index
      this.reason = 'signal_recovered'
      this.earlier = undefined
      this.previous = undefined
      this.heights = new Heights()
      this.drift = new Drift()
      this.drift.suppress(p)
    }
    p.segment = this.index
    p.reason = this.reason
    const last = this.previous
    let dt = 0
    if (last) {
      dt = elapsed(p, last)
      const meters = distance(p, last)
      const speed = meters / dt
      const old = this.earlier
      if (!(this.heights.dense >= 15 && dt > 30 && meters > 10)) {
        this.totals.meters += meters
      }
      this.earlier = dt <= 30 ? last : undefined
      if (dt <= 30 && speed >= 0.3) {
        this.totals.moving += dt
      } else if (dt <= 30 && speed >= 0.15 && old) {
        const interval = elapsed(p, old)
        const progress = distance(p, old)
        const a = elevation(old)
        const b = elevation(p)
        const climb = a !== undefined && b !== undefined && Math.abs(a - b) >= 2
        if (interval > dt && interval <= 40 && progress >= (distance(last, old) + meters) * 0.75 &&
          progress / interval >= (climb ? 0.15 : 0.2)) {
          this.totals.moving += dt
        }
      }
    }
    this.heights.add(p, dt, this.totals)
    this.previous = p
    this.trusted = p.time
    this.corner = undefined
    out.push(p)
  }

  ingest(p: Point, now: number): Point[] {
    const out: Point[] = []
    if (!(Math.abs(p.lat) <= 90 && Math.abs(p.lon) <= 180 && p.accuracy >= 0 && p.accuracy <= 50 &&
      p.time >= this.start && p.time <= now + 2000 && p.time > this.seen)) {
      return out
    }
    this.seen = p.time
    const a = this.previous
    if (!a) {
      this.drift.suppress(p)
      this.accept(p, out)
      return out
    }
    const gap = (p.time - this.trusted) / 1000
    const dt = elapsed(p, a)
    const d = distance(p, a)
    const noise = Math.max(3, Math.min(12, Math.min(a.accuracy, p.accuracy) * 0.5))
    if (gap > 120 || (this.heights.dense >= 15 && gap > 30 && d > 10) || (gap > 30 && d > Math.max(100, gap * 2))) {
      this.fast = []
      this.confirmed = false
      this.accept(p, out, true)
      return out
    }
    const speed = d / Math.max(gap, Math.min(5, dt))
    const inconsistent = conflict(p, d, speed)
    const suspect = speed >= 15 || (speed >= 4 && (d >= 12 || inconsistent))
    if (suspect || this.fast.length) {
      this.corner = undefined
      if (this.confirmed && !inconsistent && gap <= 5 && speed >= 12 && speed < 100 && d >= noise) {
        this.accept(p, out)
        return out
      }
      if (this.fast.length) {
        const first = this.fast[0]
        const last = this.fast[this.fast.length - 1]
        const step = distance(p, last)
        const seconds = elapsed(p, last)
        const radius = distance(first, a)
        if ((d <= Math.max(noise, dt * 4) && step > d * 2) ||
          (radius >= 12 && d < radius * 0.65 && step >= radius * 0.4) || seconds > 5 || step / seconds > 100) {
          this.fast = []
          this.confirmed = false
        } else {
          this.fast.push(p)
          const age = elapsed(p, first)
          let path = radius
          for (let i = 1; i < this.fast.length; ++i) {
            path += distance(this.fast[i - 1], this.fast[i])
          }
          const retreat = d < path * 0.75
          const stalled = radius >= 12 && d < radius * 1.2
          if (((retreat || stalled) && age < 8 && this.fast.length < 12) || (this.fast.length < 3 && age < 5)) {
            return out
          }
          const initial = radius / elapsed(first, a)
          const following = distance(p, first) / age
          let prior = a
          let restart = -1
          for (let i = 0; i < this.fast.length; ++i) {
            const q = this.fast[i]
            const delta = distance(q, prior)
            const rate = delta / elapsed(q, prior)
            if (conflict(q, delta, rate) && delta >= 12 && (rate > Math.max(8, following * 1.5) || i > 0)) {
              restart = i
            }
            prior = q
          }
          const from = Math.max(0, restart)
          this.accept(this.fast[from], out, restart >= 0 || initial > Math.max(35, following * 4) || stalled || retreat || initial > 100)
          for (let i = from + 1; i < this.fast.length; ++i) {
            if (distance(this.fast[i], this.previous!) >= noise) {
              this.accept(this.fast[i], out)
            }
          }
          this.confirmed = restart < 0 && following >= 12
          this.fast = []
          return out
        }
      }
      if (suspect) {
        this.confirmed = false
        this.fast.push(p)
        return out
      }
    }
    this.confirmed = false
    this.trusted = p.time
    if (this.drift.suppress(p)) {
      this.corner = undefined
      return out
    }
    const bend = this.corner
    if (bend && bend.accuracy <= 5 && elapsed(p, bend) <= 5) {
      const incoming = distance(bend, a)
      const outgoing = distance(bend, p)
      if (incoming >= 1.5 && outgoing >= 1.5 && incoming + outgoing > d * 1.2 &&
        Math.max(bend.speed ?? -1, p.speed ?? -1) >= 0.5) {
        this.accept(bend, out)
        this.trusted = p.time
      }
    }
    this.corner = undefined
    const displacement = distance(p, this.previous!)
    const interval = elapsed(p, this.previous!)
    const v = p.speed ?? -1
    const slow = interval >= 6 && interval <= 15 && p.accuracy <= 5 && v >= 0.15 && v <= 0.6 &&
      displacement >= 2 && Math.abs(displacement / interval - v) <= 0.15
    if (displacement >= noise || slow) {
      this.accept(p, out)
    } else if (displacement >= 1.5 && p.accuracy <= 5) {
      this.corner = p
    }
    return out
  }
}

export function validMark(p: Point, now: number): boolean {
  return Math.abs(p.lat) <= 90 && Math.abs(p.lon) <= 180 && p.accuracy >= 0 && p.accuracy <= 100 &&
    now - p.time >= -1000 && now - p.time <= 5000
}

export function routeDistance(meters: number): string {
  return meters >= 1000 ? (meters / 1000).toFixed(1) + ' km' : Math.round(Math.max(0, meters)) + ' m'
}

export class ReferenceProgress {
  along: number
  remaining: number
  segmented: boolean

  constructor(along: number, length: number, segmented: boolean) {
    this.along = along
    this.remaining = Math.max(0, length - along)
    this.segmented = segmented
  }
}

class RouteMatch {
  segment: number
  along: number
  meters: number

  constructor(segment: number, along: number, meters: number) {
    this.segment = segment
    this.along = along
    this.meters = meters
  }
}

export class Guidance {
  progress?: ReferenceProgress
  updatedAt: number = 0
  status: string = ''
  outside: boolean = false
  private arrived: boolean = false
  private observations: number = 0
  private first: number = 0

  private latest: number = -1

  update(p: Point, route: Point[], now: number): void {
    if (route.length < 2 || p.time <= this.latest || now - p.time < -2000 || now - p.time > 12000) {
      return
    }
    if (this.latest >= 0 && p.time - this.latest > 12000) {
      this.observations = 0
      this.outside = false
    }
    this.latest = p.time
    this.updatedAt = p.time
    this.progress = undefined
    if (!(p.accuracy >= 0 && p.accuracy <= 30 && Math.abs(p.lat) <= 90 && Math.abs(p.lon) <= 180)) {
      this.observations = 0
      this.status = '定位信号弱'
      return
    }
    const k = Math.cos(p.lat * DEG)
    let nearest = Infinity
    // Offsets restart at each break. Never project a link across a pause.
    let offset = 0
    const lengths: number[] = []
    const candidates: RouteMatch[] = []
    let closest: RouteMatch | undefined = undefined
    for (let i = 1; i < route.length; ++i) {
      const a = route[i - 1]
      const b = route[i]
      if (a.segment !== b.segment) {
        if (offset > 0) lengths.push(offset)
        offset = 0
        continue
      }
      const dx = ((b.lon - a.lon + 540) % 360 - 180) * k
      const dy = b.lat - a.lat
      const x = ((p.lon - a.lon + 540) % 360 - 180) * k
      const y = p.lat - a.lat
      const length = dx * dx + dy * dy
      const t = length === 0 ? 0 : Math.min(1, Math.max(0, (x * dx + y * dy) / length))
      const squared = (x - dx * t) ** 2 + (y - dy * t) ** 2
      nearest = Math.min(nearest, squared)
      if (length === 0) continue
      const edge = distance(a, b)
      if (squared <= (65 / (R * DEG)) ** 2) {
        const match = new RouteMatch(lengths.length, offset + edge * t, Math.sqrt(squared) * R * DEG)
        candidates.push(match)
        if (!closest || match.meters < closest.meters) closest = match
      }
      offset += edge
    }
    if (offset > 0) lengths.push(offset)
    if (!Number.isFinite(nearest)) {
      return
    }
    const meters = Math.sqrt(nearest) * R * DEG
    if (!this.arrived && meters > 35) {
      this.status = '距线路 ' + Math.round(meters) + ' 米'
      return
    }
    this.arrived = true
    if (this.outside ? meters <= 35 : meters - p.accuracy >= 50) {
      if (this.observations++ === 0) {
        this.first = p.time
      }
      if (this.outside ? (this.observations >= 2 && p.time - this.first >= 4000) :
        (this.observations >= 3 && p.time - this.first >= 8000)) {
        this.outside = !this.outside
        this.observations = 0
      }
    } else {
      this.observations = 0
    }
    this.status = this.outside ? '已偏离线路 ' + Math.round(meters / 5) * 5 + ' 米' : '在线路上'
    if (this.outside || !closest || closest.meters > 35 + p.accuracy) return
    // Overlapping legs and nearby switchbacks may give two credible positions.
    const tolerance = Math.max(5, p.accuracy)
    for (const candidate of candidates) {
      if (candidate.meters <= closest.meters + tolerance &&
        (candidate.segment !== closest.segment || Math.abs(candidate.along - closest.along) > Math.max(40, tolerance * 3))) {
        return
      }
    }
    this.progress = new ReferenceProgress(closest.along, lengths[closest.segment], lengths.length > 1)
  }
}
