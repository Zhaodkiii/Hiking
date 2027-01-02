import { Frame, Geometry, Pin, Place, Point, Stroke, Trail, centerOf, decodeLines, fit, segments, tint, valid } from './Models'

// Mirrors LiveMapSupport.swift. A late roster may decide the preview,
// but never override an explicit route choice or a restored screen.
export class LiveRouteVisibility {
  pending:boolean
  visible:boolean
  constructor(wait:boolean,visible:boolean=true) {
    this.pending=wait
    this.visible=!wait && visible
  }
  preview():void {
    if(this.pending)this.visible=true
  }
  receive(people:Pin[],now:number):void {
    if(this.pending)this.choose(!people.some((p:Pin)=>!p.mine && p.expires>now))
  }
  choose(visible:boolean):void {
    this.pending=false
    this.visible=visible
  }
}

// Keep the overview camera independent of updates to the people and chat feeds.
// A detail replaces only the selected line and does not change the framing.
export class LiveTracks {
  lines:Stroke[] = []
  versions:string[] = []
  pins:Pin[] = []
  firstActive:number = -1
  selected:Stroke[] = []

  constructor(routes:Trail[],place:Place|undefined,version:string,detail?:Geometry) {
    routes.forEach((route:Trail,index:number) => {
      const chosen = version === route.version_id
      const parts = chosen && detail ? decodeLines(detail) : segments(route)
      const color = tint(index)
      parts.forEach((points:Point[]) => {
        const line = new Stroke(points,color)
        if (chosen) this.selected.push(line)
        else { this.lines.push(line); this.versions.push(route.version_id) }
      })
    })
    if (this.selected.length) {
      this.firstActive = this.lines.length
      this.selected.forEach((stroke:Stroke) => {this.lines.push(stroke);this.versions.push(version)})
      const start = this.selected[0].points[0]
      const last = this.selected[this.selected.length-1].points
      const end = last[last.length-1]
      this.pins.push(new Pin('start','起点',start))
      const dx = (end.lon-start.lon)*Math.cos(start.lat*Math.PI/180)
      if (Math.hypot(dx,end.lat-start.lat)*111195 > 25) this.pins.push(new Pin('end','终点',end))
    }
    const center = place ? centerOf(place) : undefined
    if (!version && place && center) this.pins.push(new Pin('mountain',place.name,center))
    if (place?.guide?.sights) {
      for (const sight of place.guide.sights) {
        if (valid(sight.lat,sight.lon)) this.pins.push(new Pin('sight:'+sight.name,sight.name,new Point(sight.lat!,sight.lon!)))
      }
    }
  }

  camera(place:Place|undefined,width:number,height:number,editing:boolean=false):Frame {
    const top = Math.min(height*.31,156)
    const bottom = Math.min(height*.49,editing ? 174 : 356)
    const lines = this.selected.length ? this.selected : this.lines
    const focus = fit(lines,place ? centerOf(place) : undefined,Math.max(80,width-134),Math.max(60,height-top-bottom))
    return lines.length ? focus.shift(-29,(top-bottom)/2) : focus
  }
}

// Markers and lines share the same projection, including GCJ‑02 and rotation.
// Test against individual segments so gaps between legs are never selectable.
export function segmentDistance(x:number,y:number,ax:number,ay:number,bx:number,by:number):number {
  const dx=bx-ax
  const dy=by-ay
  const t=Math.max(0,Math.min(1,((x-ax)*dx+(y-ay)*dy)/Math.max(1e-8,dx*dx+dy*dy)))
  return Math.hypot(ax+t*dx-x,ay+t*dy-y)
}

// Each public grid cell gets one button. Resolve its members again on tap,
// since the roster and expiry times can change while the sheet is open.
export function teamCell(pin:Pin):string {
  return 'nearby:'+pin.point.lat+','+pin.point.lon
}
export function nearbyBadges(rows:Pin[],now:number):Pin[]{
  const cells=new Map<string,Pin[]>()
  const ids=new Set<string>()
  for (const row of rows){
    if(row.expires<=now||ids.has(row.id))continue
    ids.add(row.id)
    const key=teamCell(row)
    const group=cells.get(key)
    if(group)group.push(row)
    else cells.set(key,[row])
  }
  const result:Pin[]=[]
  cells.forEach((group:Pin[],key:string)=>{
    const first=group[0]
    result.push(new Pin(key,group.length>1?group.length+' 支队伍':first.label,first.point,'#5856D6'))
  })
  return result
}
