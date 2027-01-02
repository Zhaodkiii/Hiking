import { session } from '../recording/Session'
import { LineIcon } from '../core/LineIcon'
import { BrowseCover, highlightedParts, searchMetrics, HomeRouteRow, RouteSlider, summary, metrics, BrowseState, readBrowse, storeBrowse, groupBadges, BadgeGroup, clusterTarget, SearchItem, RecentPlaces } from './HomeBrowse'
import { AnimatorResult } from '@kit.ArkUI'
import { chooseMap } from '../core/MapProvider'
import { geoLocationManager } from '@kit.LocationKit'
import { abilityAccessCtrl, common } from '@kit.AbilityKit'
import { api } from '../core/Api'
import { TrailTabs } from '../core/Theme'
import { Cluster, Frame, Page, Pin, Place, Point, Region, Trail, Navigate, centerOf, clamp, fit, distance, level, segments, release, paths, placePhotos } from './Models'
import { ink, secondary, Glass, Glyph, TraceIcon, Star, say } from './Components'
import { TrailMap } from './TrailMap'
import { openCatalog, bookmarks, togglePlace } from './Offline'
import { PlaceView } from './PlaceView'
import { RouteView, SavedView } from './RouteView'

@Component
export struct Explore {
  @Prop revision: number = 0
  @Prop route: string = 'home'
  @Prop targetId: string = ''
  navigate: Navigate = () => {}
  aboutToAppear(): void { openCatalog(getContext(this).filesDir) }
  build() {
    Column() {
      if (this.route === 'place' || this.route === 'live') {
        PlaceView({ placeId: this.targetId, live: this.route === 'live', navigate: this.navigate })
      } else if (this.route === 'route') {
        RouteView({ target: this.targetId, navigate: this.navigate })
      } else if (this.route === 'favorites' || this.route === 'offline') {
        SavedView({ start: this.route === 'offline' ? 0 : 1, navigate: this.navigate })
      } else {
        Home({ navigate: this.navigate, revision: this.revision })
      }
    }.width('100%').height('100%').backgroundColor(Color.White)
  }
}

// A location requested by the user only moves the map. Live sharing requires a separate explicit action.
async function locate(context: common.UIAbilityContext): Promise<Point> {
  const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context,
    ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'])
  if (!result.authResults.includes(0)) throw new Error('定位未授权')
  const fix = await geoLocationManager.getCurrentLocation()
  return new Point(fix.latitude, fix.longitude)
}
const layers: string[] = ['mixed', 'places', 'routes']
const distances: string[] = ['all', 'short', 'medium', 'long']
const lengths: string[] = ['不限距离', '5 公里以内', '5–10 公里', '10 公里以上']

const orders:string[] = ['默认排序','距离从短到长','距离从长到短']
let dismissBrowse:(()=>boolean)|undefined
export function browseBack():boolean { return dismissBrowse ? dismissBrowse() : false }

@Component
struct Home {
  @StorageProp('hiking.map.provider') private provider:string = 'native'
  @State private previewHeight:number = 77
  @Prop @Watch('refresh') revision: number = 0
  navigate: Navigate = () => {}
  @State private frame: Frame = new Frame()
  @State private here?: Point = undefined
  @State private routes: Trail[] = []
  @State private places: Place[] = []
  @State private choices: Pin[] = []
  @State private clusters: Cluster[] = []
  @State private regions: Region[] = []
  @State private region: string = ''
  @State private layer: number = 0
  @State private length: number = 0
  @State private order: number = 0
  @State private loading: boolean = false
  @State private error: boolean = false
  @State private cursor: string = ''
  @State private relief: boolean = false
  @State private satellite: boolean = false
  @State private hybrid:boolean = false
  @State private searching: boolean = false
  @State private term: string = ''
  @State private travel: number = 0
  @State private high: number = 810
  @State private widthVp: number = 390
  @State private expanded:string[] = []
  @State private scope:number = 0
  @State private placeCursor:string=''
  @State private history:SearchItem[] = []
  @State private recording:string = ''
  private recent = new RecentPlaces()
  private scroller = new Scroller()
  private original?:Frame
  private beforeSearch:number = 0
  private beforeY:number = 0
  private owner:string = ''
  private restoreY:number = 0
  private active:boolean = true
  private dragList:boolean = false
  private dismiss:()=>boolean = ()=>{
    if(this.choices.length){this.setChoices([]);return true}
    if(this.searching&&this.previewRoute){this.returnResults();return true}
    if(this.searching) { this.setSearch(false);return true }
    if(this.previewRoute) { this.closePreview();return true }
    if(this.travel>1) { this.snap(0);return true }
    return false
  }
  @State private previewRoute?:Trail = undefined
  @State private marked:string[] = []
  @State private locating: boolean = false
  private start: number = 0
  private drawer?:AnimatorResult
  private timer: number = -1
  private serial: number = 0
  private pageScope:string = ''
  private bearing:number = 0
  private panelBase():number { return this.recording && !this.searching ? 198 : 150 }
  private first: boolean = true

  aboutToAppear(): void {
    dismissBrowse=this.dismiss
    this.owner=api.userId
    const ctx=getContext(this) as common.UIAbilityContext
    this.history=this.recent.read(ctx)
    this.marked=bookmarks().map((item:Place)=>item.id)
    try {
      session.attach(ctx)
      this.recording=session.hike?(session.active?'返回录制地图':'徒步已暂停'):''
    } catch (_) {}
    const b=readBrowse()
    if(b.owner===this.owner && b.frame){
      this.frame=b.frame
      this.layer=b.layer
      this.region=b.region
      this.order=b.order
      this.length=b.length
      this.satellite=b.satellite
      this.hybrid=b.hybrid
      this.expanded=b.expanded.slice()
      this.term=b.term
      this.beforeSearch=b.beforeSearch
      this.beforeY=b.beforeY
      this.searching=b.searching
      this.scope=b.scope
      this.previewRoute=b.route
      this.original=b.original
      this.restoreY=b.scroll
      this.travel=b.detent===2?this.upperStop():b.detent===1?this.middleStop():0
      this.first=false
    }
    this.refresh()
    this.regionsList()
  }
  aboutToDisappear(): void {
    if(dismissBrowse===this.dismiss)dismissBrowse=undefined
    this.active=false
    const b=new BrowseState()
    b.owner=this.owner
    b.frame=new Frame(this.frame.lat,this.frame.lon,this.frame.zoom)
    b.layer=this.layer
    b.region=this.region
    b.order=this.order
    b.length=this.length
    b.satellite=this.satellite
    b.hybrid=this.hybrid
    b.expanded=this.expanded.slice()
    b.term=this.term
    b.searching=this.searching
    b.scope=this.scope
    b.detent=this.travel>this.middleStop()+2?2:this.travel>1?1:0
    b.route=this.previewRoute
    b.original=this.original
    b.scroll=this.scroller.currentOffset()?.yOffset ?? 0
    b.beforeSearch=this.beforeSearch
    b.beforeY=this.beforeY
    storeBrowse(b)
    this.stopSnap()
    clearTimeout(this.timer)
    this.serial++
  }
  private async regionsList(): Promise<void> {
    try {
      this.regions = (JSON.parse(await api.get('hiking/regions/?limit=100')) as Page<Region>).items
    } catch (_) {}
  }
  private async findLocation(): Promise<void> {
    if (this.locating) return
    this.locating = true
    try {
      const p = await locate(getContext(this) as common.UIAbilityContext)
      if(!this.active)return
      if(this.searching)this.setSearch(false)
      this.snap(0)
      this.here = p
      this.change(new Frame(p.lat, p.lon, 13))
    } catch (_) { say('无法定位，请检查位置开关和应用权限') }
    finally { this.locating = false }
  }
  private upperStop(): number { return Math.max(0, this.high - this.panelBase() - 48) }
  private middleStop(): number { return Math.max(0, this.upperStop() - this.high * 0.44) }
  private stopSnap():void {
    const current = this.drawer
    this.drawer = undefined
    current?.cancel()
  }
  private snap(value: number): void {
    this.stopSnap()
    if (value > 0) this.closePreview()
    const start = Number.isFinite(this.travel) ? this.travel : 0
    const end = clamp(Number.isFinite(value)?value:0, 0, this.upperStop())
    if (Math.abs(start-end) < 1) { this.travel=end;return }
    // Keep the search header and tabs mounted during changes of detent.
    const drawer = this.getUIContext().createAnimator({
      duration:300,easing:'ease-out',delay:0,fill:'forwards',direction:'normal',iterations:1,begin:0,end:1
    })
    this.drawer=drawer
    drawer.onFrame=(t:number)=>{ if (this.drawer===drawer && Number.isFinite(t)) this.travel=start+t*(end-start) }
    drawer.onFinish=()=>{
      if (this.drawer!==drawer) return
      this.travel=end
      this.drawer=undefined
    }
    drawer.play()
  }
  private change(f: Frame): void {
    if(this.searching && this.previewRoute){
      this.frame=f
      return
    }
    this.previewRoute=undefined
    this.original=undefined
    this.first = false
    this.frame = f

    // Search and region queries are independent of the map viewport.
    if (!this.searching && !this.region) {
      // Cursors belong to the old bounds, even during the debounce interval.
      this.cursor=''
      this.placeCursor=''
      this.defer()
    }
  }
  private defer(): void {
    this.serial++
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.refresh(), 280)
  }
  private refresh(): void {
    clearTimeout(this.timer)
    this.fetchPage(false)
  }
  private queryBounds():string {
    // Frame.query takes a north-up viewport. After rotation its bounding box must
    // still cover the screen corners. Bearing is expressed in radians.
    const angle=this.provider==='amap' && Number.isFinite(this.bearing) ? this.bearing : 0
    const c=Math.abs(Math.cos(angle)), s=Math.abs(Math.sin(angle))
    return this.frame.query(this.widthVp*c+this.high*s, this.high*c+this.widthVp*s)
  }
  private async fetchPage(more: boolean): Promise<void> {
    const request = ++this.serial
    // Keep the previous markers on camera changes only. Never carry a cursor or
    // a badge from a different filter, search or account into the next request.
    const scope=JSON.stringify([api.userId, this.region, String(this.length), String(this.layer),
      this.searching ? 'search' : 'browse', String(this.scope), this.term.trim()])
    if (scope !== this.pageScope) {
      this.pageScope=scope
      this.routes=[]
      this.places=[]
      this.clusters=[]
      this.choices=[]
      this.cursor=''
      this.placeCursor=''
      more=false
    }
    this.loading = true
    this.error = false
    if(this.searching && !this.term.trim()){
      this.routes=[]
      this.places=[]
      this.clusters=[]
      this.loading=false
      this.cursor=''
      this.placeCursor=''
      return
    }
    const search = this.searching || this.region.length > 0
    const q = encodeURIComponent(this.term.trim())
    const area = '&region=' + encodeURIComponent(this.region)
    const bounds = this.queryBounds()
    const after = more && this.cursor ? '&cursor=' + encodeURIComponent(this.cursor) : ''
    let path = search ? 'hiking/routes/?explore=true&limit=30&q=' + q :
      'hiking/map-window/?' + bounds + '&layer=' + layers[this.layer] + '&distance=' + distances[this.length]
    if (search && this.length === 1) path += '&max_distance_m=5000'
    if (search && this.length === 2) path += '&min_distance_m=5001&max_distance_m=10000'
    if (search && this.length === 3) path += '&min_distance_m=10001'
    try {
      const emptyRoutes:Page<Trail>={items:[]}
      const emptyPlaces:Page<Place>={items:[]}
      const wantRoutes=(!this.searching || this.scope!==1) && (!more || !!this.cursor)
      const wantPlaces=search && (!this.searching || this.scope!==2) && (!more || !!this.placeCursor)
      const placeAfter=more?'&cursor='+encodeURIComponent(this.placeCursor):''
      const responses=await Promise.all([
        wantRoutes?api.get(path+area+after):Promise.resolve(''),
        wantPlaces?api.get('hiking/destinations/?limit=30&q='+q+area+placeAfter):Promise.resolve('')
      ])
      const page=responses[0]?JSON.parse(responses[0]) as Page<Trail>:emptyRoutes
      const list=responses[1]?JSON.parse(responses[1]) as Page<Place>:emptyPlaces
      const matches=list.items
      if (request !== this.serial || this.owner !== api.userId) return
      const old: Place[] = more ? this.places.slice() : []
      matches.concat(page.destinations ?? []).forEach((p: Place) => {
        if (!old.some((o: Place) => o.id === p.id)) old.push(p)
      })
      this.places = (this.searching?this.scope:this.layer) === 2 ? [] : old
      this.routes = (this.searching?this.scope:this.layer) === 1 ? [] : more ? this.routes.concat(page.items) : page.items
      // Density responses are single-page. Detail pagination has no clusters.
      this.clusters = page.clusters ?? []
      this.cursor = page.next_cursor ?? ''
      this.placeCursor = list.next_cursor ?? ''
      if (this.first && this.clusters.length === 1 && !search && !this.routes.length && !this.places.length && !this.cursor) {
        const p = this.clusters[0]
        // The initial response describes the whole country, not this viewport.
        this.first = false
        this.frame = new Frame(p.lat, p.lon, 10.1).shift(0,-24)
        this.refresh()
        return
      }
      this.first = false
      if (this.restoreY>0){
        const y=this.restoreY
        this.restoreY=0
        setTimeout(()=>{if(this.active)this.scroller.scrollTo({xOffset:0,yOffset:y})},100)
      }
    } catch (_) {
      if (request === this.serial) this.error = true
    } finally {
      if (request === this.serial) this.loading = false
    }
  }
  private ordered(): Trail[] {
    const result = this.routes.slice()
    if (this.order !== 0) result.sort((a: Trail, b: Trail) => (a.distance_m - b.distance_m) * (this.order === 1 ? 1 : -1))
    return result
  }
  private badgeGroups(): BadgeGroup[] {
    const rows: Pin[]=[]
    this.places.forEach((p: Place) => {
      const center = centerOf(p)
      if (center) {
        const pin=new Pin('place:' + p.id, p.name + (p.published_route_count ? ' · '+p.published_route_count+'条' : ''), center)
        pin.browseCount=p.published_route_count??0
        rows.push(pin)
      }
    })
    this.routes.forEach((r: Trail) => {
      if (this.places.some((p: Place) => p.id === r.destination_id)) return
      const line = segments(r)[0]
      if (line) rows.push(new Pin('route:' + r.id, distance(r) + ' km', line[0]))
    })
    return groupBadges(rows,this.frame)
  }
  private clusterId(c:Cluster):string { return 'cluster:'+c.lat+':'+c.lon }
  private markers(): Pin[] {
    if(this.searching && this.previewRoute)return []
    const rows: Pin[] = []
    this.clusters.forEach((c: Cluster) => {
      rows.push(new Pin(this.clusterId(c), c.routes > 0 ? c.routes + ' 条线路' : c.places + ' 个地点', new Point(c.lat, c.lon)))
    })
    this.badgeGroups().forEach((group:BadgeGroup)=>rows.push(group.badge()))
    if (this.here) rows.push(new Pin('here', '', this.here, '#1584F7'))
    return rows
  }
  private setChoices(pins:Pin[]):void {
    this.getUIContext().animateTo({duration:160,curve:Curve.EaseOut},()=>{this.choices=pins})
  }
  private choiceTitle(pin:Pin):string {
    const key=pin.id.split(':')[1]
    return pin.id.startsWith('place:') ? this.places.find((p:Place)=>p.id===key)?.name??pin.label :
      this.routes.find((r:Trail)=>r.id===key)?.title??pin.label
  }
  @Builder
  private choiceMenu(){
    Stack(){
      Row().width('100%').height('100%').backgroundColor('#1F000000').onClick(()=>this.setChoices([]))
      Scroll(){
        Column({space:8}){
          ForEach(this.choices,(pin:Pin)=>{
            Text(this.choiceTitle(pin)).fontSize(17).fontWeight(FontWeight.Medium).width('100%')
              .textAlign(TextAlign.Center).constraintSize({minHeight:48}).padding({left:12,right:12,top:10,bottom:10})
              .backgroundColor('#BFFFFFFF').borderRadius(22)
              .onClick(()=>{this.setChoices([]);this.select(pin.id)})
          },(pin:Pin)=>pin.id)
        }.width('100%')
      }.padding(14).width(Math.min(310,this.widthVp-32))
        .constraintSize({maxHeight:Math.max(96,this.high-this.panelBase()-24)})
        .backgroundColor('#AAFFFFFF').backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .borderRadius(32).clip(true).accessibilityText('选择地点或线路')
    }.position({x:0,y:0}).width('100%').height(this.high-this.panelBase()).zIndex(5)
      .transition(TransitionEffect.OPACITY)
  }
  private select(id:string):void {
    const pair=id.split(':')
    if(pair[0]==='group'){
      const group=this.badgeGroups().find((g:BadgeGroup)=>g.badge().id===id)
      if(!group)return
      const target=group.target(this.widthVp,this.high,this.panelBase())
      this.snap(0)
      if(target)this.change(target)
      else this.setChoices(group.entries)
    } else if(pair[0]==='cluster'){
      const c=this.clusters.find((cell:Cluster)=>this.clusterId(cell)===id)
      if(!c)return
      this.snap(0)
      this.change(clusterTarget(c,this.frame,this.widthVp,this.panelBase()))
    } else if(pair[0]==='place'){
      const p=this.places.find((item:Place)=>item.id===pair[1])
      if(p)this.openPlace(p,true)
    } else if(pair[0]==='route'){
      const t=this.routes.find((item:Trail)=>item.id===pair[1])
      if(t)this.focus(t)
    }
  }
  private openPlace(p:Place,live:boolean):void {
    this.remember({id:p.id,title:p.name,route:'place',subtitle:this.regionName(p)})
    this.navigate(live?'live':'place',p.id)
  }
  private regionName(p:Place):string {
    return this.regions.find((r:Region)=>r.region_code===p.region_code)?.name || '地点'
  }
  private remember(item:SearchItem):void {
    if(!this.searching)return
    this.history=[item].concat(this.history.filter((r:SearchItem)=>r.id!==item.id||r.route!==item.route)).slice(0,12)
    this.recent.write(this.history)
  }
  private forget(id:string):void {
    this.history=this.history.filter((r:SearchItem)=>r.id!==id)
    this.recent.write(this.history)
  }
  private related(p:Place):Trail[] {return this.ordered().filter((t:Trail)=>t.destination_id===p.id)}
  private ungrouped():Trail[] {
    if(this.searching)return this.ordered()
    return this.ordered().filter((t:Trail)=>!this.places.some((p:Place)=>p.id===t.destination_id))
  }
  private carousel():Trail[] {
    const items=this.ungrouped()
    return this.previewRoute&&!items.some((t:Trail)=>t.id===this.previewRoute?.id)?[this.previewRoute]:items
  }
  private focus(t:Trail):void {
    if(this.searching)this.getUIContext().getFocusController().clearFocus()
    if(!this.original)this.original=this.frame
    const lines=paths([t])
    if(lines.length)this.frame=fit(lines,undefined,this.widthVp-76,Math.max(120,this.high-370)).shift(0,-55)
    this.previewRoute=t
    this.snap(0)
  }
  private returnResults():void {
    this.closePreview()
    this.snap(this.middleStop())
  }
  private closePreview():void {
    if(this.original)this.frame=this.original
    this.original=undefined
    this.previewRoute=undefined
  }
  private setSearch(value:boolean):void {
    this.closePreview()
    if(value){
      this.beforeSearch=this.travel
      this.beforeY=this.scroller.currentOffset()?.yOffset??0
      setTimeout(()=>{
        if(this.active&&this.searching)this.getUIContext().getFocusController().requestFocus('hiking.home.search.field')
      },330)
    } else {
      this.getUIContext().getFocusController().clearFocus()
      this.restoreY=this.beforeY
    }
    this.placeCursor=''
    this.searching=value
    this.scope=0
    this.term=''
    this.routes=[]
    this.places=[]
    this.clusters=[]
    this.cursor=''
    this.snap(value ? this.upperStop() : this.beforeSearch)
    this.refresh()
  }
  private clearFilters():void {
    this.region=''
    this.length=0
    this.layer=0
    this.order=0
    this.closePreview()
    this.first=true
    this.frame=new Frame()
    this.refresh()
  }
  @Builder
  private layersMenu() {
    Menu() {

      MenuItemGroup({ header: '显示内容' }) {
        ForEach(['地点与线路', '仅地点', '仅线路'], (name: string, i: number) => {
          MenuItem({ content: name }).selected(this.layer === i).selectIcon(true).onClick(() => {
            this.layer = i
            this.refresh()
          })
        })
      }
      MenuItemGroup({ header: '底图' }) {
        MenuItem({ content: '标准地图' }).selected(!this.satellite).selectIcon(true).onClick(() => { this.satellite = false;this.hybrid=false })
        MenuItem({ content: '卫星地图' }).selected(this.satellite && (this.provider!=='amap' || !this.hybrid))
          .selectIcon(true).onClick(() => { this.satellite = true;this.hybrid=false })
        if (this.provider==='amap') {
          MenuItem({content:'混合地图'}).selected(this.hybrid).selectIcon(true)
            .onClick(()=>{this.satellite=true;this.hybrid=true})
        }
      }
      MenuItemGroup({ header: '地图来源' }) {
        MenuItem({ content:'原生地图' }).id('map.source.native').selected(this.provider === 'native').selectIcon(true)
          .onClick(()=>chooseMap(this.getUIContext(),false))
        MenuItem({ content:'高德地图' }).id('map.source.amap').selected(this.provider === 'amap').selectIcon(true)
          .onClick(()=>chooseMap(this.getUIContext(),true))
      }
      MenuItem({ content: '显示全部标记' }).onClick(() => {
        this.clearFilters()
      })
    }
  }
  @Builder
  private distanceMenu() {
    Menu() {
      ForEach(lengths, (name: string, i: number) => {
        MenuItem({ content: name }).selected(this.length === i).selectIcon(true)
          .onClick(() => { this.length = i; this.refresh() })
      })
    }
  }
  @Builder
  private regionsMenu() {
    Menu() {
      MenuItem({ content: '全部地区' }).onClick(() => { this.region = ''; this.refresh() })
      ForEach(this.regions, (region: Region) => {
        MenuItem({ content: region.name }).selected(this.region === region.region_code).selectIcon(true)
          .onClick(() => { this.region = region.region_code; this.refresh() })
      })
    }
  }
  @Builder
  private sortOptions() {
    Menu(){
      ForEach(orders,(name:string,i:number)=>{
        MenuItem({content:name}).selected(i===this.order).selectIcon(true).onClick(()=>{this.order=i})
      })
    }
  }
  private beginPan():void {
    this.stopSnap()
    this.start=this.travel
  }
  private pan(dy:number):void {
    if(Number.isFinite(dy))this.travel=clamp(this.start-dy,0,this.upperStop())
  }
  private drop(v:number):void {
    const value=release(this.start,this.travel,v,this.upperStop(),this.middleStop())
    if(this.searching&&value===0&&!this.previewRoute)this.setSearch(false)
    else this.snap(value)
  }
  private query(q:string):void {
    if(q===this.term)return
    if(this.previewRoute)this.snap(this.upperStop())
    if(!q.trim())this.scope=0
    this.term=q
    this.cursor=''
    this.placeCursor=''
    this.routes=[]
    this.places=[]
    this.defer()
  }
  @Builder
  private panelHeader() {
    Column() {
      Row() {
        Divider().width(33).strokeWidth(4.5).color('#C6C6C9').lineCap(LineCapStyle.Round)
      }.width('100%').height(24).justifyContent(FlexAlign.Center).id('hiking.home.handle')
        .accessibilityText(this.travel>=this.upperStop()?'收起列表':'展开列表')
        .onClick(()=>{
          if(this.previewRoute){if(this.searching)this.returnResults();else this.closePreview();return}
          const next=this.travel<this.middleStop()?this.middleStop():this.travel<this.upperStop()?this.upperStop():0
          if(this.searching&&next===0)this.setSearch(false)
          else this.snap(next)
        })
      if(this.previewRoute&&!this.searching){
        RouteSlider({routes:this.carousel(),current:this.previewRoute,navigate:this.navigate,
          close:()=>this.closePreview(),select:(t:Trail)=>this.focus(t)}).id('hiking.home.preview')
      } else if (this.searching) {
        Row({space:10}) {
          Search({value:this.term,placeholder:'搜索地点或线路'}).height(42).layoutWeight(1)
            .backgroundColor('#E8E8ED').defaultFocus(!this.term).maxLength(120).id('hiking.home.search.field')
            .onFocus(()=>{if(this.previewRoute)this.snap(this.upperStop())})
            .onSubmit(()=>{this.getUIContext().getFocusController().clearFocus();this.refresh()})
            .onChange((q:string)=>this.query(q))
          Text('取消').fontColor(ink).height(44).onClick(()=>this.setSearch(false))
        }
        if(this.term.trim()){
          Row(){
            ForEach(['全部','地点','线路'],(name:string,i:number)=>{
              Text(name).fontSize(13).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center).layoutWeight(1)
                .height(28).borderRadius(14).backgroundColor(this.scope===i?Color.White:Color.Transparent)
                .id('home.scope.'+i).onClick(()=>{
                  if(this.scope!==i){this.scope=i;this.snap(this.upperStop());this.scroller.scrollTo({xOffset:0,yOffset:0});this.refresh()}
                })
            })
          }.width('100%').backgroundColor('#EDEDF0').padding(2).borderRadius(16).margin({top:8})
        }
        if(this.previewRoute){
          Row({space:6}){
            Column({space:4}){
              Text(this.previewRoute.title).fontSize(17).fontWeight(FontWeight.Bold).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
              Text(metrics(this.previewRoute)).fontSize(14).fontColor(secondary).maxLines(2)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Text('查看详情').fontColor(ink).fontSize(15)
            Stack(){Glyph({name:'close',color:secondary,diameter:18})}.width(44).height(44)
              .onClick(()=>this.returnResults()).accessibilityText('返回结果').id('home.search.dismiss')
          }.width('100%').height(92).id('home.search.preview')
            .onClick(()=>{if(this.previewRoute)this.openResult(this.previewRoute)})
        }
      } else {
        if(this.recording&&this.travel<1){
          Row({space:8}) {
            Circle().width(15).height(15).fill('#E8413B').stroke('#FAD4D0').strokeWidth(3)
            Text(this.recording).fontSize(16).fontWeight(FontWeight.Bold).fontColor(ink)
          }.height(46).width('100%').justifyContent(FlexAlign.Center).id('hiking.home.continue')
            .onClick(()=>this.navigate('recording',''))
        }
        Row({space:8}){
          Glyph({name:'search',color:secondary,diameter:18})
          Text('搜索地点或线路').fontSize(15.5).fontColor('#77787F')
        }.padding({left:15}).width('100%').height(42).borderRadius(23)
          .backgroundColor('#DEDEE0').onClick(()=>this.setSearch(true)).id('hiking.home.search')
      }
    }.padding({left:this.previewRoute&&!this.searching?0:15,right:this.previewRoute&&!this.searching?0:15,bottom:6}).width('100%')
      .parallelGesture(PanGesture({direction:PanDirection.Vertical}).onActionStart(()=>this.beginPan())
        .onActionUpdate((e:GestureEvent)=>this.pan(e.offsetY))
        .onActionEnd((e:GestureEvent)=>this.drop(e.velocityY)).onActionCancel(()=>this.drop(0)))
  }
  @Builder
  private resultHeading(title:string){
    Text(title).fontColor(secondary).fontSize(17).fontWeight(FontWeight.Medium)
      .padding({top:19,bottom:6}).width('100%')
  }
  @Builder
  private resultTitle(title:string){
    Text(){
      ForEach(highlightedParts(title,this.term),(part:string,i:number)=>{
        Span(part).fontWeight(i%2?FontWeight.Bold:FontWeight.Medium).fontColor(i%2?'#9C6338':'#151716')
      },(part:string,i:number)=>String(i)+part)
    }.fontSize(17)
  }
  @Builder
  private onMap(id:string,action:()=>void){
    Stack(){Glyph({name:'map',diameter:21})}.width(44).height(44).accessibilityText('在地图上查看')
      .id('home.search.map.'+id).onClick(action)
  }
  @Builder
  private placeResult(p:Place){
    Row({space:4}){
      Row({space:12}){
        Stack(){
          Glyph({name:'mountains',diameter:37,filled:true})
          if(placePhotos(p).length){Image(placePhotos(p)[0]).objectFit(ImageFit.Cover).width(76).height(76)}
        }.width(76).height(76).backgroundColor('#E3ECDF').borderRadius(14).clip(true)
        Column({space:6}){
          this.resultTitle(p.name)
          Text((p.published_route_count??0)+' 条线路').fontSize(15).fontColor(secondary)
          if(p.summary){Text(p.summary).fontSize(15).fontColor(secondary).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})}
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.layoutWeight(1).onClick(()=>this.openPlace(p,false))
      if(centerOf(p)){this.onMap(p.id,()=>this.openPlace(p,true))}
    }.width('100%').padding({top:10,bottom:10}).border({width:{bottom:.5},color:'#DADADD'})
  }
  @Builder
  private trailResult(t:Trail){
    Row({space:4}){
      Row({space:12}){
        TraceIcon({trail:t,search:true})
        Column({space:6}){
          this.resultTitle(t.title)
          Text(searchMetrics(t)).fontSize(15).fontColor(secondary)
          Row({space:8}){
            if(level(t)){
              Text(level(t)).fontWeight(FontWeight.Medium).fontSize(12)
                .fontColor(t.difficulty==='easy'?ink:t.difficulty==='moderate'?'#9C6338':'#E44841')
                .padding({left:7,right:7,top:2,bottom:2}).borderRadius(12)
                .backgroundColor(t.difficulty==='easy'?'#19194C37':t.difficulty==='moderate'?'#199C6338':'#19E44841')
            }
            if(t.destination_name&&!t.title.includes(t.destination_name)){
              Text(t.destination_name).fontSize(12).fontColor(secondary).maxLines(1).layoutWeight(1)
            }
          }.width('100%')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.layoutWeight(1).onClick(()=>this.openResult(t))
      if(segments(t).length){this.onMap(t.id,()=>this.focus(t))}
    }.width('100%').padding({top:10,bottom:10}).border({width:{bottom:.5},color:'#DADADD'})
  }
  @Builder
  private searchLine(name:string,subtitle:string,icon:string,action:()=>void){
    Row({space:12}){
      Glyph({name:icon,diameter:21})
      Column({space:3}){
        Text(name).fontSize(16).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
        Text(subtitle).fontSize(13).fontColor(secondary).maxLines(2)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Glyph({name:'back',diameter:13,color:'#969699'}).rotate({angle:180})
    }.width('100%').constraintSize({minHeight:56}).onClick(action)
  }
  @Builder
  private trash(item:SearchItem){
    Button('删除').height(52).backgroundColor('#FF3B30').onClick(()=>this.forget(item.id))
  }
  @Builder
  private startSearch(){
    List({space:8,scroller:this.scroller}){
      ListItem(){this.searchLine('当前位置','在地图上查看','location',()=>this.findLocation())}
      ListItem(){
        Row(){
          Text('最近搜索').fontSize(14).fontWeight(FontWeight.Medium).fontColor(secondary)
          Blank()
          if(this.history.length){
            Text('清空').fontSize(14).fontColor(ink).height(42).onClick(()=>{
              this.getUIContext().showAlertDialog({title:'清空最近搜索？',message:'将移除此账号在本机的最近搜索。',
                primaryButton:{value:'取消',action:()=>{}},
                secondaryButton:{value:'清空',fontColor:'#DB352C',action:()=>{this.history=[];this.recent.write([])}}})
            })
          }
        }.width('100%').height(43)
      }
      if(!this.history.length){
        ListItem(){Text('暂无最近搜索').fontSize(15).fontColor(secondary).padding(8)}
      }
      ForEach(this.history,(item:SearchItem)=>{
        ListItem(){
          this.searchLine(item.title,item.subtitle,item.route==='place'?'location':'layers',()=>{
            this.remember(item)
            this.navigate(item.route,item.id)
          })
        }.swipeAction({end:{builder:()=>{this.trash(item)}}})
      },(item:SearchItem)=>item.route+item.id)
    }.layoutWeight(1).width('100%').padding({left:20,right:20})
  }
  @Builder
  private placeCard(p:Place){
    Column({space:8}){
      BrowseCover({place:p,routes:this.related(p),widthVp:this.widthVp,focus:()=>this.openPlace(p,true),
        open:()=>this.openPlace(p,false)})
      Row({space:8}){
        Column({space:4}){
          Text(p.name+'  ›').fontSize(18).fontWeight(FontWeight.Bold).maxLines(2)
          Text(this.regionName(p)).fontColor(secondary).fontSize(14)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1).onClick(()=>this.openPlace(p,false))
        if(this.related(p).length){
          Text(this.related(p).length+' 条线路  '+(this.expanded.includes(p.id)?'⌃':'⌄'))
            .fontSize(14).fontWeight(FontWeight.Bold).height(44).fontColor(ink).onClick(()=>{
              this.getUIContext().animateTo({duration:240,curve:Curve.EaseOut},()=>{
                this.expanded=this.expanded.includes(p.id)?this.expanded.filter((id:string)=>id!==p.id):this.expanded.concat(p.id)
              })
            })
        }
        Stack(){ Glyph({name:'heart',filled:this.marked.includes(p.id)}) }.height(42).width(40)
          .accessibilityText(this.marked.includes(p.id)?'取消收藏地点':'收藏地点').onClick(()=>{
            try {
              togglePlace(p)
              this.marked=bookmarks().map((item:Place)=>item.id)
            } catch(_){say('更新失败')}
          })
      }.width('100%')
      if(this.expanded.includes(p.id)){
        ForEach(this.related(p),(t:Trail,i:number)=>{
          if(i>0){Divider().color('#22000000')}
          HomeRouteRow({trail:t,index:i,navigate:this.navigate})
        },(t:Trail)=>t.version_id)
      } else if(!this.related(p).length) {
        if(p.summary){ Text(p.summary).fontColor(secondary).fontSize(14).maxLines(2) }
        Row({space:10}){
          Button('现场地图').layoutWeight(1).height(42).backgroundColor(ink).onClick(()=>this.openPlace(p,true))
          Button('地点详情').layoutWeight(1).height(42).backgroundColor('#E7F0EA').fontColor(ink).onClick(()=>this.openPlace(p,false))
        }
      }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
  @Builder
  private shortcut(label:string,icon:string,route:string){
    Row({space:6}){
      LineIcon({name:icon,side:18})
      Text(label).fontSize(14).fontWeight(FontWeight.Medium).fontColor(ink)
    }.height(49).layoutWeight(1).justifyContent(FlexAlign.Center).backgroundColor('#EFF4EE').borderRadius(15)
      .onClick(()=>{if(route==='search')this.setSearch(true)
        else this.navigate(route==='newPlan'&&!api.token?'login':route,'')})
  }
  @Builder
  private actions(){
    Column({space:14}){
      Row({space:7}){
        this.shortcut('找线路','history','search')
        this.shortcut('找同行','newPlan','findTeams')
        this.shortcut('发起计划','plans','newPlan')
      }.width('100%')
      Row({space:9}){
        this.shortcut('徒步记录','location','recording')
        this.shortcut('活动历史','history','history')
      }.width('100%')
      Row({space:10}){
        LineIcon({name:'offline',side:21})
        Text('收藏与离线线路').fontSize(15).fontWeight(FontWeight.Medium).fontColor(ink)
      }.width('100%').padding(15).border({width:1,color:'#E4E3D7'}).backgroundColor('#FFFDF6').borderRadius(15)
        .onClick(()=>this.navigate('favorites',''))
      Text('刷新首页').fontColor(ink).height(44).onClick(()=>this.refresh())
    }.width('100%')
  }
  private countLine():string {
    let n=this.places.length
    let m=this.routes.length
    this.clusters.forEach((c:Cluster)=>{n+=c.places;m+=c.routes})
    return (this.cursor||this.placeCursor?'已加载 ':'')+(n?n+' 个地点'+(m?' · ':''):'')+(m||!n?m+' 条线路':'')
  }
  private openResult(t:Trail):void {
    this.remember({id:t.id,title:t.title,route:'route',subtitle:summary(t)})
    this.navigate('route',t.id)
  }
  @Builder
  private results() {
    List({space:this.searching?0:18,scroller:this.scroller}){
      if(!this.searching){
        ListItem(){
          Row({space:7}){
            Text(this.countLine()).fontSize(14).fontWeight(FontWeight.Medium).layoutWeight(1)
            Text(orders[this.order]+' ⌄').fontColor(ink).fontSize(14).height(40)
              .bindMenu(this.sortOptions).id('home.sort')
          }.width('100%')
        }
        if(this.clusters.length){
          ListItem(){
            Row({space:7}){
              Glyph({name:'search',diameter:17,color:secondary})
              Text('放大地图或点按聚合标记查看附近线路').fontSize(14).fontColor(secondary)
            }.onClick(()=>{if(this.clusters.length===1)this.select(this.clusterId(this.clusters[0]));else this.snap(0)})
          }
        }
      }
      if(this.error||this.loading){
        ListItem(){
          Text(this.error?'加载失败，点此重试':'正在加载地点与线路').fontColor(secondary)
            .width('100%').textAlign(TextAlign.Center).height(42).onClick(()=>this.refresh())
        }
      }
      if(this.searching&&this.places.length){ListItem(){this.resultHeading('地点')}}
      ForEach(this.places,(p:Place)=>{
        ListItem(){
          if(this.searching){this.placeResult(p)}
          else {this.placeCard(p)}
        }
      },(p:Place)=>p.id+'-'+this.searching+'-'+this.order+'-'+this.routes.length)
      if(this.searching&&this.routes.length){ListItem(){this.resultHeading('线路')}}
      ForEach(this.ungrouped(),(t:Trail)=>{
        ListItem(){
          if(this.searching){
            this.trailResult(t)
          } else {
            Column({space:7}){
              BrowseCover({routes:[t],widthVp:this.widthVp,focus:()=>this.focus(t),open:()=>this.openResult(t)})
              Row(){
                Text(t.title).fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1).onClick(()=>this.openResult(t))
                Star({routeId:t.id,navigate:this.navigate})
              }
              Text(metrics(t)).fontColor(secondary).fontSize(14)
            }.alignItems(HorizontalAlign.Start).width('100%')
          }
        }
      },(t:Trail)=>t.version_id+'-'+this.searching)
      if(this.cursor||this.placeCursor){
        ListItem(){Text('加载更多地点与线路').fontColor(ink).height(46).onClick(()=>{if(!this.loading)this.fetchPage(true)})}
      } else if(!this.error&&!this.loading&&!this.places.length&&!this.routes.length&&!this.clusters.length){
        ListItem(){
          Column({space:7}){
            Text(this.searching?'没有找到地点或线路':'当前范围暂无结果').fontSize(18).fontWeight(FontWeight.Bold)
            Text('试试放大搜索范围或调整筛选').fontSize(14).fontColor(secondary)
            if(!this.searching){Button('清除筛选').onClick(()=>this.clearFilters())}
          }.width('100%').padding(15)
        }
      }
      if(!this.searching){
        ListItem(){this.actions()}
        ListItem(){
          Row(){
            Text(this.region||'地区 ⌄').fontSize(14).fontColor(ink).bindMenu(this.regionsMenu)
            Blank()
            Text(lengths[this.length]+' ⌄').fontSize(14).fontColor(ink).bindMenu(this.distanceMenu)
          }.height(44).width('100%')
        }
      }
    }.layoutWeight(1).padding({left:16,right:16}).width('100%').scrollBar(BarState.Off)
      .enableScrollInteraction(this.travel>=this.upperStop()-1).edgeEffect(EdgeEffect.None)
      .parallelGesture(PanGesture({direction:PanDirection.Vertical})
        .onActionStart((e:GestureEvent)=>{
          this.dragList=this.travel<this.upperStop()-1||(e.offsetY>0&&(this.scroller.currentOffset()?.yOffset??0)<=0)
          if(this.dragList)this.beginPan()
        })
        .onActionUpdate((e:GestureEvent)=>{if(this.dragList)this.pan(e.offsetY)})
        .onActionEnd((e:GestureEvent)=>{if(this.dragList)this.drop(e.velocityY);this.dragList=false})
        .onActionCancel(()=>{if(this.dragList)this.drop(0);this.dragList=false}))
  }
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      TrailMap({ frame: this.frame, rotatable:this.provider==='amap', strokes:this.previewRoute ? paths([this.previewRoute],true) : [], externalCredit:true,
        creditInset: this.panelBase()+this.travel+12+(this.previewRoute?this.previewHeight:0), reliefChanged:(visible:boolean) => { this.relief = visible }, pins: this.markers(), satellite: this.satellite, hybrid:this.provider==='amap' && this.hybrid,
        rotated:(angle:number)=>{this.bearing=angle}, moved: (f: Frame) => this.change(f), select: (id: string) => this.select(id) })
      Column() {
        if (!this.searching) {
          Row({ space: 10 }) {
            Glass({ name: 'profile', label: '账户', diameter: 48, action: () => this.navigate(api.token ? 'profile' : 'login', '') })
            Blank()
            if (this.error) {
              Text('加载失败，重试').fontColor(ink).padding(10).backgroundColor(Color.White).borderRadius(20)
                .onClick(() => this.refresh())
              Blank()
            }

            Glass({name:'teams',label:'队伍',diameter:48,action:()=>this.navigate('teams','')}).id('home.teams')
            Stack() {
              Glyph({ name: 'layers', diameter: 22 })
            }.backgroundColor('#88FFFFFF').backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
              .borderRadius(27).height(48).width(48).border({ width: 0.65, color: '#32000000' })
              .bindMenu(this.layersMenu).accessibilityText('图层').id('hiking.home.layers')
          }.width('100%').padding({ left: 16, right: 16 })
        }
      }.width('100%').position({x:0,y:62}).hitTestBehavior(HitTestMode.Transparent)
      if (this.travel < 180 && !this.searching && !this.previewRoute) {
          Row() {
            if (this.provider === 'native') {
              Text(this.satellite ? 'NASA GIBS' : this.relief ? 'NASA GIBS · 简略底图  © OpenStreetMap contributors' : '© OpenStreetMap contributors').fontSize(9)
              .backgroundColor('#CFFFFFFF').fontColor('#666666').margin({ left: 6 })
            }
            Blank()
            Glass({ name: 'location', label: '定位到我', diameter: 46, action: () => this.findLocation() })
              .opacity(this.locating ? 0.45 : 1)
          }.padding({right:16}).width('100%').height(50).margin({bottom:this.panelBase()+this.travel+12})
            .hitTestBehavior(HitTestMode.Transparent)
      }
      Column() {
        this.panelHeader()
        Column() {
          if (this.travel > 1) {
            if(this.searching&&!this.term.trim()){this.startSearch()}
            else {this.results()}
          }
        }.width('100%').layoutWeight(1).clip(true)
        if (!this.searching) { TrailTabs({ selected: 'home', navigate: this.navigate }) }
      }.width('100%').height(this.previewRoute?227:this.panelBase() + this.travel).backgroundColor(Color.White)
        .id('hiking.home.drawer').zIndex(3)
        .borderRadius({ topLeft: 26, topRight: 26 }).clip(true).enabled(this.choices.length===0)
      if(this.choices.length){this.choiceMenu()}
    }.height('100%').width('100%').onSizeChange((_old, next) => {
      const h = parseFloat(String(next.height))
      const w = parseFloat(String(next.width))
      if (Number.isFinite(h) && Number.isFinite(w) && h > 0 && w > 0) {
        const list=this.searching&&this.travel>=this.upperStop()-2
        this.high = h
        this.widthVp = w
        if (list || this.travel > this.upperStop()) this.travel = this.upperStop()
      }
    })
  }
}
