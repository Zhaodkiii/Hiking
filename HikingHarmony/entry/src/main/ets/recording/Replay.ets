import { Point, distance } from './Track'

interface Edge {
  from: number
  to: number
  index: number
  a: Point
  b: Point
}

interface Span {
  from: number
  to: number
}

export interface Pose {
  index: number
  lat: number
  lon: number
  altitude?: number
  heading: number
  segment: number
}

export interface Elevation {
  fraction: number
  altitude: number
  gap: boolean
}

// Swift's HikingReplayPath timing curve. Edges never connect separate GPS runs.
export class ReplayPath {
  length: number = 0
  summit?: number
  duration: number = 0
  profile: Elevation[] = []
  minimum: number = Infinity
  maximum: number = -Infinity
  private edges: Edge[] = []
  private times: number[] = [0]
  private ranges: Map<number, Span> = new Map()
  private hold: number = 0
  private arrival: number = Infinity
  private motion: number = 0

  constructor(points: Point[]) {
    let peak = 0
    let span: Span = { from: 0, to: 0 }
    for (let i = 1; i < points.length; ++i) {
      const a = points[i - 1]
      const b = points[i]
      if (a.segment !== b.segment || Math.abs(a.lon - b.lon) > 180) continue
      const meters = distance(a, b)
      if (!(meters > 0)) continue
      if (!this.edges.length || this.edges[this.edges.length - 1].a.segment !== a.segment) {
        span = { from: this.length, to: this.length }
        this.ranges.set(a.segment, span)
      }
      if (a.height !== undefined && a.height > this.maximum) {
        this.maximum = a.height
        peak = this.length
      }
      this.edges.push({ from: this.length, to: this.length + meters, index: i - 1, a: a, b: b })
      this.length += meters
      span.to = this.length
      if (b.height !== undefined && b.height > this.maximum) {
        this.maximum = b.height
        peak = this.length
      }
      this.minimum = Math.min(this.minimum, a.height ?? Infinity, b.height ?? Infinity)
    }
    if (!this.length) return
    const summit = peak / this.length
    if (summit >= 0.05 && summit <= 0.95) {
      this.summit = summit
      this.hold = 0.8
    }
    this.duration = Math.min(45, Math.max(8, 6 + 4.15 * Math.sqrt(this.length / 1000)))
    this.motion = this.duration - 2.25 - this.hold
    let total = 0
    for (let i = 0; i < 320; ++i) {
      const t = (i + 0.5) / 320
      const slope = this.grade(t) ?? 0
      const climb = Math.min(0.35, Math.abs(slope) * (slope > 0 ? 0.009 : 0.004))
      const ease = this.summit === undefined ? 0 : Math.max(0, 1 - Math.abs(t - summit) / 0.045)
      total += 1 + climb + 1.5 * Math.exp(-Math.min(t, 1 - t) * 45) + ease
      this.times.push(total)
    }
    this.times = this.times.map((t: number) => t / total)
    if (this.summit !== undefined) this.arrival = this.seconds(this.summit)
    this.makeProfile()
  }

  private makeProfile(): void {
    let previous = -1
    let last = -1
    for (let i = 0; i < this.edges.length; ++i) {
      const e = this.edges[i]
      const gap = previous !== e.a.segment || e.a.height === undefined
      if (gap && e.a.height !== undefined) {
        this.profile.push({ fraction: e.from / this.length, altitude: e.a.height, gap: true })
      }
      previous = e.a.segment
      if (e.b.height === undefined) continue
      const t = e.to / this.length
      if (t - last < 0.0015 && e.b.height !== this.maximum && e.b.height !== this.minimum &&
        i + 1 < this.edges.length && this.edges[i + 1].a.segment === e.a.segment && !gap) continue
      this.profile.push({ fraction: t, altitude: e.b.height, gap: e.a.height === undefined })
      last = t
    }
  }

  pose(progress: number): Pose {
    const target = this.length * Math.min(1, Math.max(0, progress))
    let lo = 0
    let hi = this.edges.length - 1
    if (hi < 0) throw new Error('无可回放的轨迹')
    while (lo < hi) {
      const mid = Math.floor((lo + hi) / 2)
      if (this.edges[mid].to <= target) lo = mid + 1
      else hi = mid
    }
    const edge = this.edges[lo]
    const a = edge.a
    const b = edge.b
    const t = Math.min(1, Math.max(0, (target - edge.from) / (edge.to - edge.from)))
    const lat = a.lat + (b.lat - a.lat) * t
    const lon = a.lon + (b.lon - a.lon) * t
    let height: number | undefined = undefined
    if (a.height !== undefined && b.height !== undefined) height = a.height + (b.height - a.height) * t
    else if (t === 0) height = a.height
    else if (t === 1) height = b.height
    const heading = Math.atan2((b.lon - a.lon) * Math.cos(lat * Math.PI / 180), b.lat - a.lat) * 180 / Math.PI
    return { index: edge.index, lat: lat, lon: lon, altitude: height, heading: heading, segment: a.segment }
  }

  grade(progress: number): number | undefined {
    const pose = this.pose(progress)
    const span = this.ranges.get(pose.segment)
    if (!span || pose.altitude === undefined) return undefined
    const lo = Math.max(span.from + 0.0001, progress * this.length - 30)
    const hi = Math.min(span.to - 0.0001, progress * this.length + 30)
    if (hi - lo < 24) return undefined
    const before = this.pose(lo / this.length).altitude
    const after = this.pose(hi / this.length).altitude
    if (before === undefined || after === undefined) return undefined
    const grade = (after - before) * 100 / (hi - lo)
    return Math.abs(grade) <= 100 ? grade : undefined
  }

  seconds(progress: number): number {
    if (!this.length) return 0
    const index = Math.min(1, Math.max(0, progress)) * 320
    const lo = Math.min(319, Math.floor(index))
    const fraction = this.times[lo] + (index - lo) * (this.times[lo + 1] - this.times[lo])
    return fraction * this.motion + (progress > (this.summit ?? 1) ? this.hold : 0)
  }

  progress(seconds: number): number {
    let moving = seconds
    if (seconds >= this.arrival && this.summit !== undefined) {
      if (seconds < this.arrival + this.hold) return this.summit
      moving -= this.hold
    }
    if (moving >= this.motion) return 1
    const t = Math.max(0, moving / this.motion)
    let lo = 0
    let hi = 320
    while (hi - lo > 1) {
      const mid = Math.floor((lo + hi) / 2)
      if (this.times[mid] <= t) lo = mid
      else hi = mid
    }
    return (lo + (t - this.times[lo]) / (this.times[hi] - this.times[lo])) / 320
  }
}
