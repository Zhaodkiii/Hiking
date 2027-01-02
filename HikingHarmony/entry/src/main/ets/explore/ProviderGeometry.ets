import { Frame, Point, clamp, valid, projectX, projectY } from './Models'

export type DisplayPoint = (point:Point) => Point

// Only the rendering adapter sees provider coordinates. Routes, query windows,
// location sharing and GPX data stay in WGS84, including after a map gesture.
export function wgsCenter(display:Point, toDisplay:DisplayPoint):Point {
  let candidate = new Point(display.lat,display.lon)
  for (let i = 0; i < 5; i++) {
    const projected = toDisplay(candidate)
    const dy = display.lat - projected.lat
    const dx = display.lon - projected.lon
    if (!valid(projected.lat,projected.lon) || Math.max(Math.abs(dx),Math.abs(dy)) < 1e-7) break
    candidate = new Point(clamp(candidate.lat+dy,-90,90),clamp(candidate.lon+dx,-180,180))
  }
  return candidate
}

// AMap reports camera zoom in SDK units. Calibrate against the actual visible
// width in ArkUI vp so phone density, preview cards and tablets use one scale.
export function displayZoom(width:number, west:number, east:number):number {
  if (!Number.isFinite(width) || width <= 0 || !valid(0,west) || !valid(0,east)) return Number.NaN
  const span = east >= west ? east-west : 360-west+east
  if (span <= 0) return Number.NaN
  return Math.log2(width*360/(256*span))
}

export function sameView(a:Frame,b:Frame):boolean {
  return Math.abs(a.lat-b.lat)<1e-7 && Math.abs(a.lon-b.lon)<1e-7 && Math.abs(a.zoom-b.zoom)<1e-5
}

// ArkUI reports velocity in vp/s. Integrate a cubic deceleration with the
// measured initial speed, capped at one screen to avoid excessive tile churn.
export class Glide {
  duration:number = 0
  x:number = 0
  y:number = 0
  constructor(vx:number,vy:number,width:number,height:number) {
    const speed = Math.hypot(vx,vy)
    if (!Number.isFinite(speed) || speed < 120 || width <= 0 || height <= 0) return
    const seconds = Math.min(0.44,0.16+speed/9200)
    const scale = Math.min(seconds/3,width/Math.max(1,Math.abs(vx)),height/Math.max(1,Math.abs(vy)))
    this.x = vx*scale
    this.y = vy*scale
    this.duration = Math.round(seconds*1000)
  }
}

// Pinching around a moving centroid combines translation and zoom. Keep the
// geographic point under the initial fingers locked to the new centroid.
export function zoomAt(origin:Frame, amount:number, startX:number, startY:number, x:number, y:number):Frame {
  if (!Number.isFinite(amount) || amount <= 0) return origin
  const anchor = origin.shift(-startX,-startY)
  anchor.zoom = clamp(origin.zoom + Math.log2(amount),2,18)
  return anchor.shift(x,y)
}

// Derive the SDK's screen axes from the actual projected endpoints instead of
// assuming the sign or origin of its camera bearing. Tilt stays disabled.
export function screenAngle(left:Point,right:Point):number {
  if (!valid(left.lat,left.lon) || !valid(right.lat,right.lon)) return Number.NaN
  const d = projectX(right.lon)-projectX(left.lon)
  const dx = d-Math.round(d)
  const dy = projectY(right.lat)-projectY(left.lat)
  if (Math.hypot(dx,dy) < 1e-10) return Number.NaN
  return Math.atan2(dy,dx)
}

export class MapAxes {
  private cos:number
  private sin:number
  constructor(angle:number) {
    this.cos = Math.cos(angle)
    this.sin = Math.sin(angle)
  }
  x(dx:number,dy:number):number { return dx*this.cos+dy*this.sin }
  y(dx:number,dy:number):number { return dy*this.cos-dx*this.sin }
}
