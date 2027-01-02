import { Point } from './Track'
import { Point as Place, Stroke } from '../explore/Models'

export function duration(ms: number): string {
  const seconds = Math.max(0, Math.floor(ms / 1000))
  const hours = Math.floor(seconds / 3600)
  return (hours ? hours.toString() + ':' : '') + Math.floor(seconds / 60 % 60).toString().padStart(hours ? 2 : 1, '0') +
    ':' + (seconds % 60).toString().padStart(2, '0')
}

export function lines(points: Point[], color: string = '#2374F2', end: number = points.length): Stroke[] {
  const result: Stroke[] = []
  const stride = Math.max(1, Math.floor(end / 3200))
  for (let i = 0; i < end; ++i) {
    const p = points[i]
    const first = !i || p.segment !== points[i - 1].segment
    if (first) {
      result.push(new Stroke([], color))
    }
    if (first || i % stride === 0 || i === end - 1 || points[i + 1].segment !== p.segment) {
      result[result.length - 1].points.push(new Place(p.lat, p.lon))
    }
  }
  return result
}

const vectors: Record<string, string> = {
  'waypoint':'M12 18 V9 M12 9 A3 3 0 1 1 12.1 9 M7 15 C1 16 1 21 12 21 C23 21 23 16 17 15',
  'pinpoint':'M3 12 A9 9 0 1 0 21 12 A9 9 0 1 0 3 12 M12 8 A4 4 0 1 0 12.1 8',
  'switch':'M7 9 L12 4 L17 9 M7 15 L12 20 L17 15',
  'cross':'M6 6 L18 18 M6 18 L18 6',
  'layers':'M2 8L12 2L22 8L12 14ZM2 12L12 18L22 12M2 16L12 22L22 16',
  'globe':'M22 12 A10 10 0 1 1 2 12 A10 10 0 1 1 22 12 M2 12 H22 M12 2 Q3 12 12 22 Q21 12 12 2',
  'weak': 'M2 2 L22 22 M10 8 L21 3 L16 15 M7 10 L2 12 L10 14 L12 22 L14 17',
  'dots':'M5 12 H5.4 M12 12 H12.4 M19 12 H19.4',
  'cloud': 'M8 18 H6 A4 4 0 0 1 5 10 A7 7 0 0 1 19 10 A4 4 0 0 1 18 18 H16 M12 11 V22 M8 18 L12 22 L16 18',
  'close': 'M5 9 L12 16 L19 9',
  'back': 'M15 4 L7 12 L15 20',
  'more': 'M10 6 L16 12 L10 18',
  'add': 'M4 12 H20 M12 4 V20',
  'search': 'M15 15 L21 21 M17 10 A7 7 0 1 1 3 10 A7 7 0 1 1 17 10',
  'map': 'M2 5 L9 2 L15 6 L22 3 V19 L15 22 L9 18 L2 21 Z M9 2 V18 M15 6 V22',
  'gps': 'M2 11 L21 3 L13 22 L11 13 Z',
  'history': 'M4 8 A9 9 0 1 1 3 15 M3 3 V9 H9 M12 6 V12 L16 15',
  'info': 'M21 12 A9 9 0 1 1 3 12 A9 9 0 1 1 21 12 M10 11 H12 V17 H14 M10 17 H12 M12 7 V7.5',
  'walk': 'M15 4 A1.5 1.5 0 1 1 12 4 A1.5 1.5 0 1 1 15 4 M11 8 L9 14 L5 21 M5 12 L7 9 L12 8 L16 12 H20 M9 14 L14 16 L16 22 M20 9 V21 M7 6 L5 9',
  'mark': 'M12 22 Q4 14 4 9 A8 8 0 0 1 20 9 Q20 14 12 22 M15 9 A3 3 0 1 1 9 9 A3 3 0 1 1 15 9',
  'camera': 'M2 6 H7 L9 3 H15 L17 6 H22 V20 H2 Z M16 13 A4 4 0 1 1 8 13 A4 4 0 1 1 16 13',
  'chat': 'M2 12 A10 9 0 1 1 9 20 L3 22 L5 18 Q2 16 2 12',
  'pause': 'M8 5 V19 M16 5 V19',
  'resume': 'M6 3 L20 12 L6 21 Z',
  'stop': 'M5 5 H19 V19 H5 Z'
}

@Component
export struct Glyph {
  @Prop type: string = 'map'
  @Prop color: string = '#161D14'
  @Prop side: number = 21
  build() {
    Stack() {
      Path().commands(vectors[this.type]).stroke(this.color).strokeWidth(this.type === 'pause' || this.type === 'dots' ? '4px' : this.type === 'back' ? '2.6px' : '1.9px')
        .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
        .fill(['resume', 'stop', 'gps'].includes(this.type) ? this.color : Color.Transparent)
        .width('24px').height('24px')
        .scale({x: this.getUIContext().vp2px(this.side) / 24, y: this.getUIContext().vp2px(this.side) / 24})
    }.width(this.side).height(this.side)
  }
}

@Component
export struct RoundControl {
  @Prop type: string = 'back'
  @Prop label: string = '返回'
  @Prop tint:string = '#161D14'
  @Prop side:number = 44
  action: () => void = () => {}
  build() {
    Button({ type: ButtonType.Circle }) {
      Glyph({ type: this.type, side: this.side*0.49, color:this.tint })
    }.width(this.side).height(this.side).backgroundColor('#85FFFFFF').backdropBlur(20)
      .shadow({radius:3,color:'#10000000',offsetY:1})
      .border({ width: 0.5, color: '#28102317' }).accessibilityText(this.label).onClick(this.action)
  }
}
