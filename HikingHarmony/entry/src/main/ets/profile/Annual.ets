import { PINE } from '../core/Theme'
import { Hike } from '../recording/Session'

export interface Annual {
  year:number
  count:number
  seconds:number
  ascent:number
  months:number[]
  activity_ids?:string[]
}

// A historical activity migrated to this account is distinct from a GPX route.
// The latter is a reference file and is never counted as a completed walk.
interface MigratedRecord { importedHistory?:boolean }

export function yearSummary(records:Hike[],cloud?:Annual):Annual {
  const zone = 8*3600000
  const year = cloud?.year ?? new Date(Date.now()+zone).getUTCFullYear()
  const summary:Annual = {year:year,months:cloud?.months.slice() ?? new Array<number>(12).fill(0),
    seconds:cloud?.seconds ?? 0,ascent:cloud?.ascent ?? 0,count:cloud?.count ?? 0}
  if (cloud && (!cloud.activity_ids || cloud.months.length !== 12)) return summary
  const ids = new Set<string>((cloud?.activity_ids ?? []).map((v:string) => v.toLowerCase()))
  records.forEach((record:Hike) => {
    if (record.imported) return
    if (cloud && !(record as MigratedRecord).importedHistory) return
    const id = record.id.toLowerCase()
    if (ids.has(id) || !/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(id)) return
    const time = new Date(record.start + zone)
    if (time.getUTCFullYear() !== year) return
    ids.add(id)
    summary.months[time.getUTCMonth()] += record.totals.meters
    summary.count++
    summary.ascent += record.totals.ascent
    summary.seconds += record.active/1000
  })
  return summary
}

// Monotone interpolation keeps the curve bounded between the monthly totals.
export function slopes(values:number[]):number[] {
  const tangents:number[] = []
  for (let i=0;i<values.length;i++) {
    const a = values[i]-values[Math.max(0,i-1)]
    const b = values[Math.min(i+1,values.length-1)]-values[i]
    tangents.push(i===0 ? b : i===values.length-1 ? a : a*b <= 0 ? 0 : 2*a*b/(a+b))
  }
  return tangents
}

@Component
export struct Trend {
  @Prop @Watch('draw') values:number[] = []
  private canvas:CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private ready:boolean = false

  private draw():void {
    if (!this.ready) return
    const c = this.canvas
    const w = c.width, h = c.height
    c.clearRect(0,0,w,h)
    const peak = Math.max(0,...this.values)
    if (!peak || this.values.length < 2) {
      c.fillStyle = PINE
      c.fillRect(0,h/2-1,w,2)
      return
    }
    const step = w/(this.values.length-1)
    const y = this.values.map((n:number) => h-1-(h-3)*n/peak)
    const m = slopes(y)
    c.beginPath()
    c.moveTo(0,y[0])
    for (let i=1;i<y.length;i++) {
      c.bezierCurveTo((i-2/3)*step,y[i-1]+m[i-1]/3,(i-1/3)*step,y[i]-m[i]/3,i*step,y[i])
    }
    c.strokeStyle = PINE
    c.lineWidth = 2
    c.stroke()
    c.lineTo(w,h)
    c.lineTo(0,h)
    c.closePath()
    const gradient = c.createLinearGradient(0,0,0,h)
    gradient.addColorStop(0,'rgba(0,99,77,0.21)')
    gradient.addColorStop(1,'rgba(0,99,77,0)')
    c.fillStyle = gradient
    c.fill()
  }
  build() {
    Canvas(this.canvas).onReady(() => { this.ready=true; this.draw() }).height(52).width('100%')
      .accessibilityText('月度趋势')
  }
}
