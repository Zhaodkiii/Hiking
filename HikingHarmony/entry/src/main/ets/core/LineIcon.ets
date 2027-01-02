import { PINE } from './Theme'

const paths: Record<string,string> = {
  'import':'M2 10V20H22V10M12 2V15M7 10L12 15L17 10',
  'newPlan':'M3 21Q3 13 10 13Q17 13 17 21H3 M6 7A4 4 0 1 0 14 7A4 4 0 1 0 6 7 M16 10H23 M19 6V14',
  'eye':'M1 12Q12 -4 23 12Q12 28 1 12Z M8 12A4 4 0 1 0 16 12A4 4 0 1 0 8 12',
  'settings':'M10 2H14L15 5L17 6L20 5L22 9L20 11V13L22 15L20 19L17 18L15 19L14 22H10L9 19L7 18L4 19L2 15L4 13V11L2 9L4 5L7 6L9 5Z M8 12A4 4 0 1 0 16 12A4 4 0 1 0 8 12',
  'hanger':'M9 6A3 3 0 1 1 12 9V11L22 17Q24 20 20 20H4Q0 20 2 17L12 11',
  'history':'M2 5L9 2L15 6L22 3V19L15 22L9 18L2 21Z M9 2V18M15 6V22',
  'favorites':'M5 21V4Q5 2 7 2H17Q19 2 19 4V21L12 16Z',
  'offline':'M12 2V17M6 11L12 17L18 11M4 21H20',
  'plans':'M5 4H19Q22 4 22 7V18Q22 21 19 21H5Q2 21 2 18V7Q2 4 5 4 M2 9H22M7 3V6M17 3V6M7 13H8M12 13H13M17 13H18M7 17H8M12 17H13',
  'identity':'M12 2L21 5V11Q20 19 12 22Q4 19 3 11V5Z M8 12L11 15L17 9',
  'privacy':'M5 12V6Q6 4 8 6V11V3Q9 1 11 3V10V2Q13 0 14 2V10V4Q16 2 17 4V14L19 10Q22 8 21 12L18 19Q16 23 10 22Q5 21 5 12Z',
  'location':'M2 11L22 2L13 22L11 13Z',
  'cloud':'M7 20A5 5 0 0 1 6 10A7 7 0 0 1 20 11A5 5 0 0 1 19 20Z',
  'storage':'M3 16L6 5H18L21 16V20H3Z M3 15H21M16 18H18',
  'notification':'M4 18Q6 14 6 9A6 6 0 1 1 18 9Q18 14 20 18Z M10 21Q12 23 14 21',
  'terms':'M5 2H14L20 8V22H5Z M14 2V8H20M8 12H16M8 16H16',
  'privacyPolicy':'M5 10H19V21H5Z M8 10V6A4 4 0 1 1 16 6V10',
  'about':'M1 19L9 5L13 11L16 7L23 19Z M6 11L9 13L12 10'
}
@Component
export struct LineIcon {
  @Prop name:string = ''
  tint:string = PINE
  side:number = 24
  build() {
    Stack() {
      Path().commands(paths[this.name] ?? paths['identity']).stroke(this.tint).fill(Color.Transparent)
        .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).strokeWidth('1.75px')
        .width('24px').height('24px').scale({x:vp2px(this.side)/24,y:vp2px(this.side)/24})
    }.width(this.side).height(this.side)
  }
}
