import { Pin, clamp } from './Models'
import { Glyph } from './Components'
import { Portrait } from '../social/Common'

export function browseBadge(pin:Pin):boolean {
  return isBrowseId(pin.id)
}

export function isBrowseId(id:string):boolean {
  return id.startsWith('route:') || id.startsWith('place:') || id.startsWith('cluster:') || id.startsWith('group:')
}

// A single layout for on-screen ArkUI pins and AMap's geographic marker textures.
@Builder
export function badgeContent(pin:Pin, wide:number) {
  if (pin.members.length) {
    Stack() {
      if (pin.members.length > 1) {
        Text(String(pin.members.length)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(Color.White)
      } else {
        Portrait({url:pin.avatar || '',name:pin.label,lookIndex:pin.style,outfit:pin.outfit,diameter:40})
      }
    }.width(46).height(46).borderRadius(23)
      .backgroundColor(pin.members.length > 1 ? '#2ABA59' : pin.color)
      .shadow({radius:6,color:'#30000000',offsetY:2})
    Path().commands('M0 0L7 7L14 0Z').width('14px').height('7px').stroke(Color.Transparent)
      .fill(pin.members.length > 1 ? '#2ABA59' : pin.color).scale({x:vp2px(1),y:vp2px(1)}).translate({y:2})
  } else if(pin.id.startsWith('nearby:')){
    Row({space:5}){
      Glyph({name:'teams',diameter:20,color:'#FFFFFF',filled:true})
      Text(pin.label).fontSize(14).fontColor(Color.White).constraintSize({maxWidth:114})
        .maxLines(pin.label.includes('\n')?2:1).textOverflow({overflow:TextOverflow.Ellipsis})
    }.padding({left:10,right:12}).height(34).borderRadius(17).backgroundColor('#5856D6')
      .border({width:1.5,color:'#FFFFFF'}).shadow({radius:4,color:'#38000000',offsetY:2})
  } else if(browseBadge(pin)){
    Row({space:5}){
      if(pin.id.startsWith('place:')){
        Stack(){
          Path().commands('M1 18L8 6L12 11L15 8L23 18Z').fill(Color.White).stroke(Color.Transparent)
            .width('24px').height('24px').scale({x:vp2px(.63),y:vp2px(.63)})
        }.width(17).height(17).borderRadius(9).backgroundColor('#30C759')
      } else if(pin.id.startsWith('route:')){
        Row().width(8).height(8).borderRadius(4).backgroundColor(pin.color)
      } else {
        Stack(){
          Path().commands('M1 7L12 1L23 7L12 13Z M1 11L12 17L23 11 M1 16L12 22L23 16')
            .stroke('#30C759').fill('#30C759').strokeWidth('2px')
            .width('24px').height('24px').scale({x:vp2px(.75),y:vp2px(.75)})
        }.width(18).height(18)
      }
      Text(pin.label).fontSize(13).fontWeight(FontWeight.Bold).fontColor('#132119')
        .constraintSize({maxWidth:clamp(wide*.46-42,36,156)}).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
    }.padding({left:9,right:10,top:6,bottom:6}).borderRadius(18)
      .backgroundColor(Color.White).shadow({radius:7,color:'#29000000',offsetY:2})
  } else if (pin.id==='mountain') {
    Stack() {
      Row().width(32).height(32).borderRadius(16).backgroundColor('#006348')
        .border({width:2,color:'#FFFFFF'}).shadow({radius:5,color:'#37000000',offsetY:2})
      Path().commands('M1 17L8 6L12 11L15 8L23 17ZM7 11H10L8 8Z')
        .fill(Color.White).stroke(Color.Transparent).width('24px').height('24px')
        .scale({x:vp2px(.85),y:vp2px(.85)})
    }.width(34).height(34)
  } else {
  if (pin.label.length) {
    Row({space:5}) {
      Text(pin.label).fontSize(13).fontWeight(FontWeight.Bold).fontColor('#132119')
        .constraintSize({ maxWidth: 155 }).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
      .padding({ left: 11, right: 11, top: 6, bottom: 6 }).borderRadius(18)
      .constraintSize({ maxWidth: 200 })
      .backgroundColor(Color.White).shadow({ radius: 7, color: '#29000000', offsetY: 2 })
  }
  Stack() {
    Row().height(pin.id === 'start' || pin.id === 'end' ? 25 : 20).width(pin.id === 'start' || pin.id === 'end' ? 25 : 20)
      .borderRadius(13).backgroundColor(pin.color).border({color:'#FFFFFF',width:2})
      .shadow({ radius: 5, color: '#3A000000', offsetY: 2 })
    if (pin.id === 'start' || pin.id === 'end') {
      Path().commands(pin.id === 'start' ? 'M1 10L16 2L10 16L9 10Z' : 'M3 1H15V10H5V16H3Z')
        .fill(Color.White).stroke(Color.Transparent).width('18px').height('18px').scale({x:vp2px(.8),y:vp2px(.8)})
    }
  }
  }
}
