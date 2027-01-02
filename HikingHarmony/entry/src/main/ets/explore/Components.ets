import { api } from '../core/Api'
import { Trail, Navigate, segments, Point, projectX, projectY, distance, duration, tint } from './Models'
import { promptAction } from '@kit.ArkUI'

export const ink: string = '#194C37'
export const secondary: string = '#87878C'
export const paper: string = '#F2F2F7'
export function say(message: string): void {
  promptAction.showToast({ message: message, duration: 1900 })
}

function outline(name: string): string {
  switch (name) {
    case 'profile':
      return 'M12 2A10 10 0 1 0 12 22A10 10 0 1 0 12 2M12 6A3.1 3.1 0 1 1 12 12.2A3.1 3.1 0 1 1 12 6M5.4 19Q12 11 18.6 19'
    case 'map': return 'M2 5L8 2L16 5L22 2V19L16 22L8 19L2 22ZM8 2V19M16 5V22'
    case 'mountains': return 'M1 18L7 8L13 18ZM10 10L14 4L23 18H15ZM5 8L7 4L9 8Z'
    case 'search': return 'M10 3A7 7 0 1 1 10 17A7 7 0 1 1 10 3M15 15L21 21'
    case 'layers': return 'M2 8L12 2L22 8L12 14ZM7 11L2 15L12 21L22 15L17 11'
    case 'location': return 'M3 11L21 3L13 21L11 13Z'
    case 'teams':
      return 'M8 5A3 3 0 1 1 8 11A3 3 0 1 1 8 5M2 19Q2 13 8 13Q14 13 14 19ZM16 5A3 3 0 1 1 16 11A3 3 0 1 1 16 5M16 13Q22 13 22 19L17 19'
    case 'favorite': return 'M5 21V4Q5 2 7 2H17Q19 2 19 4V21L12 16Z'
    case 'heart': return 'M12 21L3.5 12Q-1 5 6 3Q10 2 12 6Q15 2 18 3Q25 5 20.5 12Z'
    case 'back': return 'M15.5 3L6.5 12L15.5 21'
    case 'close': return 'M5 5L19 19M5 19L19 5'
    case 'expand': return 'M3 10V3H10M3 3L10 10M21 14V21H14M21 21L14 14'
    case 'download': return 'M12 2A10 10 0 1 0 12 22A10 10 0 1 0 12 2M12 6V17M7 12L12 17L17 12'
    case 'share': return 'M8 9H5Q3 9 3 11V20Q3 22 5 22H19Q21 22 21 20V11Q21 9 19 9H16M12 15V2M7 7L12 2L17 7'
    default: return 'M12 2A10 10 0 1 0 12 22A10 10 0 1 0 12 2M11 11H12V17M10 17H14M12 6V8'
  }
}

@Component
export struct Glyph {
  @Prop name: string = 'back'
  @Prop color: string = ink
  @Prop filled: boolean = false
  @Prop diameter: number = 22
  build() {
    Stack() {
      Path().commands(outline(this.name)).fill(this.filled ? this.color : Color.Transparent)
        .stroke(this.color).strokeWidth(this.name === 'back' ? '2.6px' : '1.8px')
        .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
        .width('24px').height('24px')
        .scale({ x: vp2px(this.diameter) / 24, y: vp2px(this.diameter) / 24 })
    }.height(this.diameter).width(this.diameter)
  }
}

@Component
export struct Glass {
  @Prop name: string = 'back'
  @Prop label: string = '返回'
  @Prop diameter: number = 46
  action: () => void = () => {}
  build() {
    Stack() {
      Glyph({ name: this.name, diameter: this.diameter > 48 ? 23 : 20 })
    }.width(this.diameter).height(this.diameter).borderRadius(32)
      .backgroundBlurStyle(BlurStyle.COMPONENT_THIN).backgroundColor('#78FFFFFF')
      .border({ width: 0.65, color: '#32000000' }).accessibilityText(this.label).onClick(this.action)
  }
}

interface FavoriteResponse { is_favorite: boolean }

@Component
export struct Star {
  @Prop routeId: string = ''
  @Prop diameter: number = 21
  @State private active: boolean = false
  @State private pending: boolean = false
  navigate: Navigate = () => {}
  aboutToAppear(): void { this.read() }
  private url(): string { return 'hiking/me/favorites/' + this.routeId + '/' }
  private async read(): Promise<void> {
    if (!api.token || api.guest || !this.routeId) return
    const owner = api.userId
    try {
      const result = JSON.parse(await api.get(this.url())) as FavoriteResponse
      if (owner === api.userId && !this.pending) this.active = result.is_favorite
    } catch (_) {}
  }
  private async toggle(): Promise<void> {
    if (!api.token || api.guest) { this.navigate('login', ''); return }
    if (this.pending) return
    this.pending = true
    try {
      if (this.active) await api.delete(this.url())
      else await api.put(this.url(), '{}')
      this.active = !this.active
      say(this.active ? '已收藏线路' : '已取消收藏')
    } catch (_) { say('收藏失败，请重试') }
    finally { this.pending = false }
  }
  build() {
    Stack() {
      Glyph({ name: 'favorite', diameter: this.diameter, filled: this.active })
    }.width(42).height(46).accessibilityText(this.active ? '取消收藏' : '收藏线路').onClick(() => this.toggle())
  }
}

@Component
export struct TraceIcon {
  @Prop trail: Trail
  @Prop index: number = 0
  @Prop search:boolean = false
  private c: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private draw(): void {
    const lines = segments(this.trail)
    let x = 1
    let y = 1
    let ex = 0
    let ey = 0
    lines.forEach((line: Point[]) => line.forEach((p: Point) => {
      x = Math.min(x, projectX(p.lon))
      y = Math.min(y, projectY(p.lat))
      ex = Math.max(ex, projectX(p.lon))
      ey = Math.max(ey, projectY(p.lat))
    }))
    const center = this.search?38:26
    const s = (this.search?62:33) / Math.max(ex - x, ey - y, 0.000000001)
    const c = this.c
    lines.forEach((line: Point[]) => {
      c.beginPath()
      line.forEach((p: Point, i: number) => {
        const left = center + (projectX(p.lon) - (ex + x) / 2) * s
        const top = center + (projectY(p.lat) - (ey + y) / 2) * s
        if (i === 0) c.moveTo(left, top)
        else c.lineTo(left, top)
      })
      c.strokeStyle = Color.White
      c.lineWidth = 4
      c.stroke()
      c.strokeStyle = this.search?ink:tint(this.index)
      c.lineWidth = 2
      c.stroke()
    })
  }
  build() {
    Canvas(this.c).width(this.search?76:52).height(this.search?76:52)
      .backgroundColor(this.search?'#E3ECDF':'#E5E5EA').borderRadius(this.search?14:12)
      .onReady(() => this.draw())
  }
}
@Component
export struct RouteRow {
  @Prop trail: Trail
  @Prop index: number = 0
  @Prop saved: boolean = false
  navigate: Navigate = () => {}
  build() {
    Row({ space: 12 }) {
      TraceIcon({ trail: this.trail, index: this.index })
      Column({ space: 4 }) {
        Text(this.trail.title).fontSize(18).fontWeight(FontWeight.Bold).maxLines(2)
        Text(distance(this.trail) + ' km' + (this.trail.estimated_duration_s ? ' · 约 ' +
          duration(this.trail.estimated_duration_s) : '')).fontSize(15).fontColor('#343434')
        if (this.trail.demo) {
          Text('示意线路 · 不可用于实地参考').fontColor(secondary).fontSize(11)
        } else if (this.saved) {
          Text('版本 ' + this.trail.version_no + ' · 已下载').fontColor(secondary).fontSize(12)
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Star({ routeId: this.trail.id, navigate: this.navigate, diameter: 18 })
    }.width('100%').padding({ top: 8, bottom: 8 })
      .onClick(() => this.navigate('route', this.trail.id + (this.saved ? ':' + this.trail.version_id : '')))
  }
}
