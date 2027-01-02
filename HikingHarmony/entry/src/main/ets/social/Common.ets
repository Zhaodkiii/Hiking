import { Character, Look, thumbnails } from '../profile/Character'
import { util } from '@kit.ArkTS'
import { api } from '../core/Api'

import { IM, Team, PINE, BLUE } from './Rules'
export * from './Rules'
export function uuid(): string {
  return util.generateRandomUUID()
}
export async function teamRoom(id: string): Promise<Team> {
  const team = JSON.parse(await api.get(IM + 'plan-live/' + id + '/')) as Team
  if (!team.room_id || team.plan_id !== id) throw new Error('队伍已更新，请重试')
  return team
}

@Component
export struct Header {
  @Prop title: string = ''
  @Prop glyph: string = ''
  @Prop backLabel: string = '‹'
  back: () => void = () => {}
  action: () => void = () => {}
  build() {
    Row() {
      Button({type: ButtonType.Circle}) {
        if(this.backLabel==='‹'){ SymbolIcon({symbol:'back',pen:2.4}) }
        else if (this.backLabel==='×') {SymbolIcon({symbol:'close',side:23,tint:'#173B30',pen:1.8})}
        else {Text(this.backLabel).fontSize(28)}
      }.width(44).height(44).fontColor('#152E25').fontSize(29)
        .backgroundColor('#65FFFFFF').border({width: 0.5, color: '#30000000'}).onClick(this.back)
      Text(this.title).fontSize(16).fontWeight(FontWeight.Medium).layoutWeight(1).textAlign(TextAlign.Center).maxLines(1)
      if (this.glyph) {
        Button({type: ButtonType.Circle}) {
          if(this.glyph==='♧'){ SymbolIcon({symbol:'bell',tint:'#214538'}) }
          else {Text(this.glyph).fontSize(22)}
        }.width(44).height(44).fontColor(PINE).fontSize(22)
          .backgroundColor('#65FFFFFF').border({width: 0.5, color: '#30000000'}).onClick(this.action)
      } else {
        Blank().width(44)
      }
    }.width('100%').padding({left:14, right:14}).height(60)
  }
}

@Component
export struct Portrait {
  @Prop url: string = ''
  @Prop name: string = ''
  @Prop diameter: number = 50
  @Prop lookIndex:number=-1
  @Prop outfit?:Look=undefined
  @Prop kind: string = ''
  build() {
    Stack() {
      if (this.url.startsWith('https://')) {
        Image(this.url).width('100%').height('100%').objectFit(ImageFit.Cover)
      } else if (this.kind === 'team') {
        Row({space: 1}) {
          ForEach([0, 1, 2], (i: number) => {
            Column({space: 1}) {
              Row().width(7).height(7).borderRadius(4).backgroundColor(PINE)
              Rect().width(10).height(7).radiusWidth(4).radiusHeight(4).fill(PINE)
            }.offset({y: i === 1 ? -3 : 0})
          })
        }
      } else if (this.kind === 'destination') {
        Path().commands('M1 20 L10 9 L15 13 L22 4 L35 20 Z M9 20 L15 13 M17 11 L25 10'
          .replace(/[0-9]+/g,(v:string)=>String(this.getUIContext().vp2px(Number(v)))))
          .width(36).height(24).fill(Color.Transparent).stroke(PINE).strokeWidth(1.5)
      } else {
        if(this.kind==='plan') {
          SymbolIcon({symbol:'calendar',tint:'#FFFFFF'})
        } else if(this.kind==='member'){
          Column({space:1}){
            Row().width(7).height(7).borderRadius(4).backgroundColor('#86868C')
            Rect().width(15).height(8).radiusWidth(5).radiusHeight(5).fill('#86868C')
          }
        } else if(this.outfit) {
          Character({look:this.outfit,portrait:true,thumbnail:true,yaw:0}).width(this.diameter).height(this.diameter)
        } else if(this.lookIndex>=0 && this.lookIndex<thumbnails.length){
          Image(thumbnails[this.lookIndex]).width(this.diameter*1.68).height(this.diameter*2.52)
            .objectFit(ImageFit.Fill).offset({y:this.diameter*0.71})
        } else {
          Text(this.name.slice(0,1)||'人').fontColor(PINE).fontSize(this.diameter*0.44)
        }
      }
    }.width(this.diameter).height(this.diameter).borderRadius(this.diameter / 2).clip(true)
    .backgroundColor(this.kind === 'plan' ? BLUE : this.kind==='member'?'#DEDEE0':this.kind==='direct'?'#FCE3BB':'#E2EEE4')
  }
}

const lines:Record<string,string> = {
  'close':'M4 4 L20 20 M20 4 L4 20',
  'switch':'M7 9 L12 4 L17 9 M7 15 L12 20 L17 15',
  'chevron':'M8 4 L16 12 L8 20',
  'down':'M5 9 L12 16 L19 9',
  'silent':'M3 3 L21 21 M6 8 L6 12 L4 16 H15 M9 5 Q17 2 18 10 V13 M10 20 Q12 22 14 20',
  'mic':'M8 6 C8 1 16 1 16 6 V12 C16 17 8 17 8 12 Z M4 10 V12 C4 22 20 22 20 12 V10 M12 20 V23 M8 23 H16',
  'expand':'M3 10 V3 H10 M3 3 L10 10 M14 14 L21 21 M14 21 H21 V14',
  'undo':'M10 5 L3 11 L10 17 M4 11 H15 Q21 11 21 18',
  'redo':'M14 5 L21 11 L14 17 M20 11 H9 Q3 11 3 18',
  'messages':'M9 16 H7 L4 19 V16 H3 Q1 16 1 14 V6 Q1 4 3 4 H14 Q16 4 16 6 V9 M10 9 H21 Q23 9 23 11 V17 Q23 19 21 19 H20 V22 L16 19 H10 Q8 19 8 17 V11 Q8 9 10 9 Z',
  'person':'M8 7 C8 1 16 1 16 7 C16 13 8 13 8 7 M4 21 C4 11 20 11 20 21 Z',
  'account':'M2 5 H22 V19 H2 Z M6 10 C6 7 10 7 10 10 C10 13 6 13 6 10 M5 16 Q8 11 11 16 M14 10 H19 M14 14 H19',
  'phone':'M7 3 Q4 1 3 5 Q2 13 11 19 Q17 23 21 19 Q22 17 17 14 Q16 13 14 16 Q10 14 8 10 Q11 8 10 7 Z',
  'mail':'M2 5 H22 V19 H2 Z M2 6 L12 14 L22 6 M2 18 L9 12 M22 18 L15 12',
  'clock':'M2 12 C2 0 22 0 22 12 C22 24 2 24 2 12 M12 6 V12 H7',
  'deactivate':'M6 7 C6 2 14 2 14 7 C14 12 6 12 6 7 M11 20 H2 Q2 13 9 13 H12 M14 18 C14 13 22 13 22 18 C22 23 14 23 14 18 M16 18 H20',
  'copy':'M8 8 H21 V22 H8 Z M5 16 H3 V2 H16 V5',
  'done':'M4 13 L9 18 L21 5',
  'device':'M6 3 H18 V21 H6 Z M10 18 H14 M10 5 H14',
  'topics':'M4 4 H10 V10 H4 Z M14 4 H20 V10 H14 Z M4 14 H10 V20 H4 Z M14 14 H20 V20 H14 Z',
  'moon':'M10 3 Q5 17 21 16 C15 27 1 20 4 10 Q5 5 10 3 Z',
  'pin':'M9 6 C9 2 15 2 15 6 C15 10 9 10 9 6 M12 10 V21',
  'bell':'M4 17 L6 14 V10 Q6 4 12 4 Q18 4 18 10 V14 L20 17 Z M10 20 Q12 23 14 20 M12 2 V4',
  'back':'M16 4 L8 12 L16 20',
  'plus':'M12 4 V20 M4 12 H20',
  'more':'M3 12 H5 M11 12 H13 M19 12 H21',
  'filter':'M2 6 H22 M5 12 H19 M8 18 H16',
  'search':'M17 10 C17 20 3 20 3 10 C3 0 17 0 17 10 M15 15 L22 22',
  'smile':'M2 12 C2 -1 22 -1 22 12 C22 25 2 25 2 12 M8 14 Q12 19 16 14 M8 9 H9 M15 9 H16',
  'calendar':'M4 3 H20 Q22 3 22 5 V19 Q22 21 20 21 H4 Q2 21 2 19 V5 Q2 3 4 3 Z M2 6 H22 M2 8 H22 M6 12 H7 M10 12 H11 M14 12 H15 M18 12 H19 M6 16 H7 M10 16 H11 M14 16 H15',
  'route':'M5 5 C5 1 11 1 11 5 C11 9 5 9 5 5 M8 8 C8 14 17 12 17 16 M14 19 C14 15 20 15 20 19 C20 23 14 23 14 19',
  'chat':'M5 4 H19 Q22 4 22 7 V16 Q22 18 19 18 H12 L7 22 V18 H5 Q2 18 2 16 V7 Q2 4 5 4 Z',
  'join':'M2 9 V3 H8 M16 3 H22 V9 M22 15 V21 H16 M8 21 H2 V15 M6 7 V17 M10 7 V17 M13 7 V17 M18 7 V17 M21 12 H3',
  'invite':'M4 7 C4 1 13 1 13 7 C13 13 4 13 4 7 M11 19 H2 Q2 13 8 13 H13 M13 16 C13 10 22 10 22 16 C22 22 13 22 13 16 M15 16 H20 M17 14 V18',
  'checked':'M12 2 L15 5 H19 V9 L22 12 L19 15 V19 H15 L12 22 L9 19 H5 V15 L2 12 L5 9 V5 H9 Z M8 12 L11 15 L16 9'
}

@Component
export struct SymbolIcon {
  @Prop symbol:string=''
  @Prop tint:string='#101010'
  @Prop side:number=24
  @Prop pen:number=1.9
  private commands():string{
    const ratio=this.getUIContext().vp2px(this.side)/24
    return (lines[this.symbol]||'').replace(/[0-9]+/g,(v:string)=>String(Number(v)*ratio))
  }
  build(){
    Path().commands(this.commands()).width(this.side).height(this.side).strokeWidth(this.pen)
      .stroke(this.tint).strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).fill(Color.Transparent)
  }
}
