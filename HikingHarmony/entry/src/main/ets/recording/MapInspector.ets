import { chooseMap } from '../core/MapProvider'
import { api } from '../core/Api'
import { Page, Place } from '../explore/Models'
import { Glyph, RoundControl } from './Shared'
import { Point } from './Track'

const INK = '#161D14'
const GREEN = '#00634D'

@Component
export struct MapInspector {
  @StorageProp('hiking.map.provider') private provider:string = 'native'
  @Prop panel: string = ''
  @Link satellite: boolean
  @Link hybrid: boolean
  @Link trackVisible: boolean
  @Link marksVisible: boolean
  @Prop fix?:Point = undefined
  @Prop status:string = ''
  @Prop locating:boolean = false
  @Prop issue:string = ''
  @Prop routeOffset:string = ''
  @Prop available:number = 330
  @Prop hasTarget:boolean = false
  removeTarget:()=>void = ()=>{}
  close: () => void = () => {}
  locate: () => void = () => {}
  select: (p:Place) => void = () => {}
  @State private details: boolean = false
  @State private text: string = ''
  @State private matches: Place[] = []
  @State private hint: string = ''
  private serial: number = 0
  private timer: number = -1

  aboutToDisappear(): void {
    this.serial++
    clearTimeout(this.timer)
  }
  private search(value:string):void {
    if(value===this.text && this.hint==='正在搜索…') return
    const seq = ++this.serial
    clearTimeout(this.timer)
    this.text = value
    this.matches = []
    this.hint = ''
    if (!value.trim()) return
    this.hint = '正在搜索…'
    this.timer = setTimeout(() => { this.fetch(value.trim(),seq) },260)
  }
  private async fetch(query:string,seq:number):Promise<void> {
    try {
      const result = JSON.parse(await api.get('hiking/destinations/?limit=30&q='+encodeURIComponent(query))) as Page<Place>
      if (seq !== this.serial) return
      this.matches = result.items.filter((item:Place) => typeof item.center_lat === 'number' && typeof item.center_lon === 'number' &&
        Math.abs(item.center_lat)<=90 && Math.abs(item.center_lon)<=180)
      this.hint = this.matches.length ? '' : '没有找到相关地点'
    } catch (_) {
      if (seq === this.serial) this.hint = '地点搜索失败，轻点重试'
    }
  }
  private selectedStyle():string {
    if (this.provider === 'amap' && this.hybrid) return 'hybrid'
    return this.satellite ? 'satellite' : 'standard'
  }
  @Builder
  styleItem(style:string,name:string) {
    Column({space:9}) {
      Glyph({type:style==='hybrid'?'layers':style==='satellite'?'globe':'map',side:25})
      Text(name).fontSize(15)
    }.layoutWeight(1).padding(14).backgroundColor(this.selectedStyle() === style ? '#3034C759' : '#1034C759')
      .borderRadius(12).border({width:1,color:this.selectedStyle() === style ? INK : Color.Transparent})
      .accessibilityText(name+(this.selectedStyle()===style?'，已选中':''))
      .onClick(() => { this.satellite = style!=='standard'; this.hybrid = style==='hybrid' }).id('map-'+style)
  }
  @Builder
  layerSettings() {
    Row() {
      ForEach(['图层','细节'],(name:string,i:number) => {
        Text(name).fontSize(14).textAlign(TextAlign.Center).layoutWeight(1).height(29)
          .backgroundColor(this.details === (i===1) ? Color.White : Color.Transparent)
          .borderRadius(14).onClick(() => {
            this.getUIContext().animateTo({duration:170,curve:Curve.EaseOut},()=>this.details=i===1)
          }).id(i===0?'recording.layers.base':'recording.layers.details')
      })
    }.padding(3).width(166).backgroundColor('#12000000').borderRadius(18).alignSelf(ItemAlign.Center)
    if (this.details) {
      Row() {
        Text('沿途标记').layoutWeight(1)
        Toggle({type:ToggleType.Switch,isOn:this.marksVisible}).selectedColor(GREEN)
          .onChange((v:boolean) => { this.marksVisible=v })
      }
      Row() {
        Text('本次轨迹').layoutWeight(1)
        Toggle({type:ToggleType.Switch,isOn:this.trackVisible}).selectedColor(GREEN)
          .onChange((v:boolean) => { this.trackVisible=v })
      }
    } else {
      Text('底图').fontSize(17).fontWeight(FontWeight.Bold)
      Row({space:10}) {
        this.styleItem('standard','标准')
        if (this.provider === 'amap') { this.styleItem('hybrid','混合') }
        this.styleItem('satellite','卫星')
      }
      Row() {
        Text('地图来源').layoutWeight(1).fontSize(16)
        Button() {
          Row({space:5}) {
            Text(this.provider==='amap'?'高德地图':'原生地图').fontColor(GREEN).fontSize(15)
            Glyph({type:'switch',color:GREEN,side:16})
          }
        }
          .backgroundColor('#0D00634D').fontColor(GREEN).fontSize(15).height(38)
          .id('recording.map.provider')
          .bindMenu([{value:'原生地图',action:()=>chooseMap(this.getUIContext(),false)},
            {value:'高德地图',action:()=>chooseMap(this.getUIContext(),true)}])
      }.width('100%')
      Text('离线时，已采集的位置和轨迹仍可显示。').fontSize(12).fontColor('#737975')
    }
  }
  @Builder
  private readout(name:string,value:string) {
    Row({space:8}) {
      Text(name).fontSize(15).fontColor('#666D67')
      Text(value).fontSize(15).fontColor(INK).layoutWeight(1).textAlign(TextAlign.End)
    }.width('100%')
  }
  @Builder
  private locationSummary() {
    if(this.fix) {
      this.readout('经度',this.fix.lon.toFixed(6)+'°')
      this.readout('纬度',this.fix.lat.toFixed(6)+'°')
      if(this.fix.accuracy>=0) {
        this.readout('水平精度','±'+Math.round(this.fix.accuracy)+' 米')
      }
      if(this.routeOffset) {
        this.readout('至参考线路的估算距离',this.routeOffset)
      }
      this.readout('采样时间',new Date(this.fix.time).toLocaleTimeString())
    } else {
      Text('尚未获得有效的位置。').fontSize(15).fontColor('#666D67')
    }
    if(this.issue) { Text(this.issue).fontSize(13).fontColor('#AF422B') }
    Button(this.locating?'正在定位…':this.fix?'重新定位':'请求当前位置').enabled(!this.locating)
      .fontColor(GREEN).backgroundColor('#1300634D').width('100%').onClick(this.locate)
  }
  @Builder
  private places() {
    Search({value:this.text,placeholder:'搜索地点'}).height(42).defaultFocus(true)
      .id('recording.place.query').onChange((value:string)=>this.search(value))
      .onSubmit((value:string)=>this.search(value))
    if(this.hasTarget) {
      Button('移除搜索标记').backgroundColor(Color.Transparent).fontColor(GREEN).height(33)
        .onClick(this.removeTarget)
    }
    if(this.hint) {
      Text(this.hint).fontColor('#767B75').fontSize(14).onClick(()=>this.search(this.text))
    }
    ForEach(this.matches,(p:Place)=>{
      Row({space:12}) {
        Glyph({type:'mark',color:GREEN,side:18})
        Text(p.name).layoutWeight(1).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
        Glyph({type:'gps',color:GREEN,side:16})
      }.height(44).width('100%').onClick(()=>this.select(p))
    },(p:Place)=>p.id)
  }
  build() {
    Column({space:8}) {
      Row({space:8}) {
        if(this.panel!=='layers') {
          if(this.panel==='info') { Glyph({type:'pinpoint',side:21,color:GREEN}) }
          Text(this.panel==='search'?'搜索地点':'位置详情').fontSize(18).fontWeight(FontWeight.Bold)
        }
        Blank()
        if(this.panel==='info') {
          Text(this.status).fontSize(13).fontColor(this.status==='GPS'?GREEN:'#AA5F00')
        }
        RoundControl({type:'cross',label:'关闭地图面板',action:this.close,side:40}).id('recording.inspector.close')
      }.width('100%')
      Scroll() {
        Column({space:this.panel==='search'?6:12}) {
          if(this.panel==='layers') {
            this.layerSettings()
          } else if(this.panel==='search') {
            this.places()
          } else {
            this.locationSummary()
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({left:8,right:8,bottom:10})
      }.width('100%').constraintSize({maxHeight:Math.max(80,Math.min(260,this.available-68))})
        .align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').padding(10).backgroundColor('#DCFFFFFF')
      .backdropBlur(24).borderRadius(20).alignItems(HorizontalAlign.Start)
      .border({width:0.6,color:'#90FFFFFF'}).shadow({radius:8,color:'#1D000000',offsetY:3})
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({y:-14})))
  }
}
