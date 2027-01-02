import { preferences } from '@kit.ArkData'
import { common } from '@kit.AbilityKit'
import { Frame, Pin, Stroke, Point, projectX, projectY, Place, Trail, Cluster, distance, level, duration, clamp, paths, fit, centerOf, placePhotos, Navigate } from './Models'
import { Glyph, ink, secondary, Star, TraceIcon } from './Components'
import { TrailMap } from './TrailMap'
import { api } from '../core/Api'

// The host is released on navigation, so retain the browsing values, never a MapView or UIContext.
export class BrowseState {
  owner: string = ''
  frame?:Frame
  layer:number = 0
  length:number = 0
  region:string = ''
  order:number = 0
  satellite:boolean = false
  hybrid:boolean = false
  term:string = ''
  searching:boolean = false
  scope:number = 0
  detent:number = 0
  scroll:number = 0
  beforeSearch:number = 0
  beforeY:number = 0
  expanded:string[] = []
  route?:Trail
  original?:Frame
}
let lastBrowse=new BrowseState()
export function readBrowse():BrowseState { return lastBrowse }
export function storeBrowse(b:BrowseState):void { lastBrowse=b }
export function recentFrame():Frame|undefined {
  const f=lastBrowse.original??lastBrowse.frame
  return f && lastBrowse.owner===api.userId?new Frame(f.lat,f.lon,f.zoom):undefined
}
// Independent of server density bins. Match HomeMapCluster.make in screen units.
export class BadgeGroup {
  entries: Pin[] = []
  anchor:Pin
  constructor(first: Pin) { this.anchor=first;this.entries.push(first) }
  badge(): Pin {
    const first=this.anchor
    if(this.entries.length===1)return first
    return new Pin('group:'+first.id,this.entries.length+' 处',first.point)
  }
  target(width:number,height:number,bottom:number): Frame | undefined {
    const a=this.anchor.point
    const meters=40075016.69*Math.cos(a.lat*Math.PI/180)
    const points=this.entries.map((p:Pin)=>p.point)
    if(points.every((p:Point)=>Math.hypot(projectX(p.lon)-projectX(a.lon),
      projectY(p.lat)-projectY(a.lat))*meters<600))return undefined
    const inset=Math.min(height*.55,bottom+24)
    const frame=fit([new Stroke(points)],a,Math.max(150,(width-150)/1.16),Math.max(64,(height-inset-100)/1.16))
    return frame.shift(0,(100-inset)/2)
  }
}
export function groupBadges(rows: Pin[], frame: Frame): BadgeGroup[] {
  const result: BadgeGroup[]=[]
  const scale=frame.scale()
  // A pan can reorder results by distance. Keep the same geographic anchor
  // while preserving the API order in the list of alternatives.
  const rank=new Map<string,number>()
  rows.forEach((pin:Pin,i:number)=>{rank.set(pin.id,i)})
  const ordered=rows.slice().sort((a:Pin,b:Pin)=>{
    const kind=Number(b.id.startsWith('place:'))-Number(a.id.startsWith('place:'))
    return kind || b.browseCount-a.browseCount || a.point.lon-b.point.lon ||
      a.point.lat-b.point.lat || (a.id===b.id?0:a.id<b.id?-1:1)
  })
  for(const pin of ordered){
    const nearby=result.find((g:BadgeGroup)=>{
      const first=g.entries[0]
      const width=pin.id.startsWith('route:')&&first.id.startsWith('route:')?80:145
      return Math.abs(projectX(first.point.lon)-projectX(pin.point.lon))*scale<width &&
        Math.abs(projectY(first.point.lat)-projectY(pin.point.lat))*scale<44
    })
    if(nearby)nearby.entries.push(pin)
    else result.push(new BadgeGroup(pin))
  }
  result.forEach((g:BadgeGroup)=>{g.entries.sort((a:Pin,b:Pin)=>(rank.get(a.id)??0)-(rank.get(b.id)??0))})
  return result
}
export function clusterTarget(c:Cluster,frame:Frame,width:number,bottom:number):Frame {
  const meters = Math.max(1,40075016.69*Math.cos(c.lat*Math.PI/180)*width)
  const targetWidth = clamp(meters/frame.scale()/4,20000,1500000)
  return new Frame(c.lat,c.lon,clamp(Math.log2(meters/targetWidth/256),2,18)).shift(0,-bottom/2)
}
export function summary(t:Trail):string {
  return (level(t) ? level(t)+' · ' : '')+distance(t)+' km'+(t.ascent_m!==undefined?' · 爬升 '+Math.round(t.ascent_m)+' m':'')
}
export function metrics(t:Trail):string {
  return summary(t)+(t.estimated_duration_s ? ' · 预计 '+duration(t.estimated_duration_s).trim() : '')
}
export function searchMetrics(t:Trail):string {
  return distance(t)+' km'+(t.ascent_m!==undefined?' · 爬升 '+Math.round(t.ascent_m)+' m':'')+
    (t.estimated_duration_s?' · 预计 '+duration(t.estimated_duration_s).trim().replace(/ /g,''):'')
}
export function highlightedParts(title:string,term:string):string[] {
  const key=term.trim().toLowerCase()
  const parts:string[]=[]
  if(!key)return [title]
  const lower=title.toLowerCase()
  let index=0
  while(index<title.length){
    const match=lower.indexOf(key,index)
    if(match<0)break
    parts.push(title.slice(index,match),title.slice(match,match+key.length))
    index=match+key.length
  }
  parts.push(title.slice(index))
  return parts
}
export interface SearchItem {
  id:string
  route:string
  title:string
  subtitle:string
}
export class RecentPlaces {
  private store?:preferences.Preferences
  private key:string = ''
  read(context:common.UIAbilityContext):SearchItem[] {
    try {
      this.store = preferences.getPreferencesSync(context,{name:'hiking_recent_places'})
      this.key = api.baseUrl + '|' + (api.userId || 'guest')
      const items = JSON.parse(this.store.getSync(this.key,'[]') as string) as SearchItem[]
      return items.filter((r:SearchItem)=> (r.route==='route'||r.route==='place') && !!r.id && !!r.title).slice(0,12)
    } catch (_) { return [] }
  }
  write(rows:SearchItem[]):void {
    try {
      this.store?.putSync(this.key,JSON.stringify(rows))
      this.store?.flush().catch(()=>{})
    } catch (_) {}
  }
}

@Component
export struct BrowseCover {
  @Prop place?:Place
  @Prop routes:Trail[] = []
  @Prop heightVp:number = 186
  @Prop widthVp:number = 330
  focus:()=>void = ()=>{}
  open:()=>void = ()=>{}
  private photos():string[] {return this.place?placePhotos(this.place):[]}
  build(){
    Stack({alignContent:Alignment.TopStart}){
      if (this.photos().length) {
        Swiper(){
          ForEach(this.photos(),(url:string)=>{
            Image(url).width('100%').height('100%').objectFit(ImageFit.Cover).onClick(this.open)
          },(url:string)=>url)
        }.width('100%').height('100%').loop(false).indicator(this.photos().length>1)
      } else {
        Stack(){
          TrailMap({frame:fit(paths(this.routes),this.place?centerOf(this.place):undefined,
            Math.max(100,this.widthVp-80),this.heightVp-62),strokes:paths(this.routes),interactive:false})
            .hitTestBehavior(HitTestMode.None)
        }.width('100%').height('100%').onClick(this.focus)
      }
      Text(this.place?'地点':'线路').fontSize(12).fontColor(Color.White).fontWeight(FontWeight.Bold)
        .padding({left:11,right:11,top:6,bottom:6}).backgroundColor('#AC000000')
        .borderRadius(18).margin(10).onClick(this.focus)
    }.width('100%').height(this.heightVp).borderRadius(15).clip(true)
  }
}

@Component
export struct HomeRouteRow {
  @Prop trail:Trail
  @Prop index:number = 0
  navigate:Navigate = ()=>{}
  build(){
    Row({space:9}){
      Row({space:10}){
        TraceIcon({trail:this.trail,index:this.index}).scale({x:0.87,y:0.87})
        Column({space:4}){
          Text(this.trail.title).fontSize(16).fontWeight(FontWeight.Bold).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
          Text(summary(this.trail)).fontSize(13).fontColor(secondary).maxLines(2)
          if(this.trail.demo&&!this.trail.title.includes('演示')){Text('示意线路').fontSize(11).fontColor('#6A4B2F')}
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).onClick(()=>this.navigate('route',this.trail.id))
      Star({routeId:this.trail.id,navigate:this.navigate,diameter:19})
    }.width('100%').constraintSize({minHeight:55})
  }
}

@Component
export struct RouteSlider {
  @Prop routes:Trail[] = []
  @Prop current:Trail
  navigate:Navigate = ()=>{}
  select:(t:Trail)=>void = ()=>{}
  close:()=>void = ()=>{}
  private page():number { return Math.max(0,this.routes.findIndex((r:Trail)=>r.id===this.current.id)) }
  build(){
    Column({space:6}){
      Row(){
        if(this.current.destination_id){
          Text((this.current.destination_name || '地点详情')+'  ›').fontColor(ink).fontSize(14)
            .onClick(()=>this.navigate('place',this.current.destination_id || ''))
        }
        Blank()
        if(this.routes.length>1){Text((this.page()+1)+' / '+this.routes.length).fontSize(14).fontColor(ink)}
      }.width('100%').padding({left:19,right:19})
      Swiper(){
        ForEach(this.routes,(t:Trail,i:number)=>{
          Row({space:9}){
            Stack({alignContent:Alignment.TopStart}){
              Stack(){TraceIcon({trail:t,index:i})}.height(74).width(74).borderRadius(13)
                .backgroundColor('#E3E9E3').onClick(()=>this.navigate('route',t.id))
              Button({type:ButtonType.Circle}){Glyph({name:'close',diameter:16})}
                .width(30).height(30).backgroundColor('#EDFFFFFF').accessibilityText('关闭线路预览')
                .responseRegion({x:-5,y:-5,width:42,height:42}).onClick(this.close)
            }
            Column({space:4}){
              Text(t.title).fontSize(16).fontWeight(FontWeight.Bold).maxLines(2)
              Text(metrics(t)).fontSize(11).fontColor('#646B66').maxLines(3)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1).onClick(()=>this.navigate('route',t.id))
            Column(){
              Star({routeId:t.id,navigate:this.navigate,diameter:19})
              Button('查看详情  ›').fontSize(12).height(31).padding({left:12,right:12})
                .backgroundColor('#00634D').onClick(()=>this.navigate('route',t.id))
            }.alignItems(HorizontalAlign.End)
          }.padding({left:8,right:10}).height(91).borderRadius(20).backgroundColor('#F0F3F0')
        },(t:Trail)=>t.version_id)
      }.loop(false).indicator(false).index(this.page()).height(91).width('92%').duration(280)
        .onChange((i:number)=>{if(this.routes[i]&&i!==this.page())this.select(this.routes[i])})
    }.width('100%').padding({top:6,bottom:9}).backgroundColor(Color.White)
  }
}
