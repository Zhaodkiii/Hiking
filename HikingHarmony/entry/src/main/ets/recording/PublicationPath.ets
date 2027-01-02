import { distance, Point } from './Track'

// Public geometry carries only longitude and latitude. Do not interpolate hidden timestamps, elevation or metadata.
function interpolate(a: Point, b: Point, t: number): number[] {
  return [a.lon + (b.lon - a.lon) * t, a.lat + (b.lat - a.lat) * t]
}

export class PublicationPath {
  lines: number[][][] = []
  meters: number = 0
  bounds: number[] = [180, 90, -180, -90]
  constructor(points: Point[], length: number, left: number, right: number) {
    if (!(left >= 0 && right >= 0 && left + right < length)) return
    const limit = length - right
    let covered = 0
    let current: number[][] = []
    for (let i = 1; i < points.length; ++i) {
      const a = points[i - 1]
      const b = points[i]
      if (a.segment !== b.segment || Math.abs(a.lon - b.lon) > 180) {
        current = []
        continue
      }
      const meters = distance(a, b)
      if (!(meters > 0)) continue
      const next = covered + meters
      const low = Math.max(left, covered)
      const high = Math.min(limit, next)
      if (high > low) {
        if (!current.length) {
          this.lines.push(current)
          current.push(interpolate(a, b, (low - covered) / meters))
        }
        current.push(interpolate(a, b, (high - covered) / meters))
        this.meters += high - low
      }
      covered = next
      if (covered >= limit) break
    }
    for (const line of this.lines) {
      for (const p of line) {
        this.bounds[0] = Math.min(this.bounds[0], p[0])
        this.bounds[1] = Math.min(this.bounds[1], p[1])
        this.bounds[2] = Math.max(this.bounds[2], p[0])
        this.bounds[3] = Math.max(this.bounds[3], p[1])
      }
    }
  }

  geometry(limit: number): number[][][] {
    const room = limit - this.lines.length * 2
    if (room < 0 || Math.round(this.meters) < 1) throw new Error('公开轨迹过短或分段过多')
    let interior = 0
    for (const line of this.lines) interior += line.length - 2
    return this.lines.map((line: number[][]): number[][] => {
      if (interior <= room) return line
      const count = 2 + Math.floor(room * (line.length - 2) / interior)
      const samples: number[][] = []
      for (let i = 0; i < count; ++i) {
        samples.push(line[Math.floor(i * (line.length - 1) / (count - 1))])
      }
      return samples
    })
  }
}
