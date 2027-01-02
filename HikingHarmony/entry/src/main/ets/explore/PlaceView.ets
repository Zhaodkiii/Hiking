import { MapTeam, NearbyCard } from './NearbyCard'
import { api } from '../core/Api'
import { pasteboard } from '@kit.BasicServicesKit'
import { common, abilityAccessCtrl } from '@kit.AbilityKit'
import { geoLocationManager } from '@kit.LocationKit'
import { chooseMap } from '../core/MapProvider'
import { FieldIcon, LiveCards } from './LiveCards'
import { LiveMessages } from './LiveMessages'
import { MemberActivity, Marker, MarkerImage, snapshot } from './LiveHike'
import { Look, normalized } from '../profile/Character'
import { LiveTracks, LiveRouteVisibility, nearbyBadges, teamCell } from './LiveTracks'
import { session } from '../recording/Session'
import { MapComposer, MapRoom } from '../recording/MapComposer'
import { IM, Messages, Message, Person, Portrait, SymbolIcon, errorLabel } from '../social/Common'
import { Live } from '../social/Live'
import { Outings } from './Outings'
import { ink, secondary, Glass, Glyph, RouteRow, say } from './Components'
import { bookmarks, togglePlace, displayGeometry } from './Offline'
import { Geometry, decodeLines, Navigate, Page, Place, Trail, Frame, Day, Hour, Region, Landmark, Update, Stroke, Point, Pin, paths, fit, centerOf, valid, clusterVisitors, placePhotos } from './Models'
import { TrailMap } from './TrailMap'
import { Presence } from './Presence'

interface ContactInfo { contact_token:string, public_id?:string }
interface ReturnToField {
  owner:string
  place:string
  version:string
  until:number
  routes:boolean
  comments:boolean
  people:boolean
  teams:boolean
  satellite:boolean
  hybrid:boolean
}
let returning:ReturnToField|undefined
let dismissField:(()=>boolean)|undefined
export function liveBack():boolean {return dismissField?.()??false}

interface ChatInfo { room_id:string }

interface Visitor {
  label?:string
  sampled_at?:string
  look?:Look
  author: Person
  center: Point
  session_id: string
  expires_at: string
}
function weather(code: number): string {
  if (code === 0) return '晴'
  if (code <= 3) return '多云'
  if (code < 50) return '雾'
  if (code < 70) return '雨'
  if (code < 80) return '雪'
  if (code <= 82) return '阵雨'
  if (code < 90) return '阵雪'
  return '雷雨'
}

@Component
export struct PlaceView {
  @Prop @Watch('load') placeId: string = ''
  @Prop @Watch('load') live: boolean = false
  navigate: Navigate = () => {}
  @State private place?: Place = undefined
  @State private region: string = ''
  @State private routes: Trail[] = []
  @State private strokes: Stroke[] = []
  @State private camera: Frame = new Frame()
  @State private compactBar:boolean = false
  @State private showAbout:boolean = false
  @State private galleryOpen:boolean = false
  @State private galleryIndex:number = 0
  private pageScroll:Scroller = new Scroller()
  @State private marked: boolean = false
  @State private note: string = ''
  @State private all: boolean = false
  @State private relation: number = 0
  @State private days: Day[] = []
  @State private selected: number = 0
  @State private forecastFailed: boolean = false
  @State private dots: Pin[] = []
  @State private chosen:string[] = []
  @State private selecting:boolean = false
  @State private activity:MemberActivity=new MemberActivity()
  @State private memberID:string=''
  @State private markerID:string=''
  @State private following:boolean=false
  private inspection:number=0
  private visitors:Visitor[]=[]
  private beforeFollow?:Frame
  @State private contacting:boolean = false
  @State private nearby: Pin[] = []
  @State private lines: Message[] = []
  @State private room?: MapRoom = undefined
  @State private editing:boolean=false
  @State private dismissRequest:number=0
  private keyboardOpen:boolean=false
  private back=():boolean=>{
    if(this.showCell){this.showCell=false;return true}
    if (this.selecting) {this.dismissRoster();return true}
    if (this.layers) {this.layers=false;return true}
    if (this.showList) {this.showList=false;return true}
    if (this.sharePanel) {this.sharePanel=false;return true}
    if (this.locationError) {this.locationError=false;return true}
    if (this.editing) {this.dismissRequest++;return true}
    returning=undefined
    return false
  }
  private leave(page:string,id:string):void {
    if (this.live && !['login','back'].includes(page)) {
      returning={owner:api.userId,place:this.placeId,version:this.selectedVersion,until:Date.now()+300000,
        routes:this.showRoutes,comments:this.showComments,people:this.showPeople,teams:this.showTeams,satellite:this.satellite,hybrid:this.hybrid}
    } else if (page==='back') returning=undefined
    this.navigate(page,id)
  }
  @State private unread:number=0
  @State private delayed:boolean=false
  @State private selectedVersion:string=''
  @State private fieldWidth:number=390
  @State private fieldHeight:number=838
  @State private tracks:LiveTracks=new LiveTracks([],undefined,'')
  @State private layers:boolean=false
  @State private locating:boolean=false
  @State private denied:boolean=false
  @State private locationError:boolean=false
  @State private myFix?:Point=undefined
  @State private author?:Pin=undefined
  @State private retryTrack:boolean=false
  @State private sharePanel:boolean=false
  @State private minutes:number=0
  @State private loadingRoutes:boolean=false
  private shareTimer:number=-1
  private manual:boolean=false
  private picking:boolean=false
  private detailJob:number=-1
  private detailsCache:Map<string,Geometry>=new Map<string,Geometry>()
  @StorageProp('hiking.map.provider') private mapProvider:string = 'native'
  @State private satellite: boolean = false
  @State private hybrid: boolean = false
  @State private showPeople: boolean = true
  private routeVisibility = new LiveRouteVisibility(false)
  private previewJob:number=-1
  private autoSelect:boolean=false
  @State private showRoutes: boolean = true
  @State private showComments: boolean = true
  @State private showTeams: boolean = true
  @State private nearbyData:MapTeam[]=[]
  @State private selectedTeams:MapTeam[]=[]
  @State private showCell:boolean=false
  private nearbySerial:number=0
  private nearJob:number=-1
  @State private showList: boolean = false
  @StorageProp('hikingForeground') @Watch('watchVisibility') private foreground: boolean = true
  @State private sharing: string = ''
  private lease: Presence = new Presence()
  private active: boolean = false
  private request: number = 0
  private routeSerial: number = 0
  private timer: number = -1
  private socket: Live = new Live()
  private listener: string = ''
  private refreshCounter: number = 0
  private expire: number = -1

  aboutToAppear(): void {
    this.active=true
    if (this.live) dismissField=this.back
    this.load()
  }
  aboutToDisappear(): void {
    clearTimeout(this.previewJob)
    if (dismissField===this.back) dismissField=undefined
    this.active = false
    this.request++
    this.routeSerial++
    clearTimeout(this.detailJob)
    this.disconnect()
  }
  private watchVisibility(): void {
    if (!this.active || !this.live) return
    if (this.picking) {
      if (!this.foreground) this.stopShare()
      return
    }
    if (!this.foreground) {
      this.request++
      this.routeSerial++
      clearTimeout(this.detailJob)
      this.myFix=undefined
      this.disconnect()
    }
    else this.load()
  }
  private stopShare(): void {
    clearTimeout(this.shareTimer)
    this.lease.stop()
    this.dots = this.dots.filter((p:Pin) => !p.mine)
    this.sharing = ''
  }
  private ask(avatar: boolean,minutes:number=0): void {
    const p = this.place
    if (!p || !this.foreground) return
    AlertDialog.show({
      title: avatar ? '共享我的位置' : '参与匿名统计',
      message: (avatar ? '将向地点聊天室中的用户展示头像和当前精确位置。' :
        '仅发送所在区域的网格编号，用于现场人数统计，不发送精确坐标。') +
        '离开现场地图或切到后台时停止采集。网络中断时，已有标记将在有效期内自动移除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '同意并开始', action: () => {
        if (!this.foreground || !this.active || this.placeId !== p.id) return
        this.stopShare()
        if (avatar && minutes>0) this.shareTimer=setTimeout(()=>this.stopShare(),minutes*60000)
        this.sharing = '等待有效定位'
        this.lease.start(getContext(this) as common.UIAbilityContext, p, avatar, (error: string) => {
          if (error) { this.sharing = ''; say(error) }
          else { this.sharing = avatar ? '正在共享位置' : '正在参与匿名统计'; this.livePage() }
        })
      } }
    })
  }
  private disconnect(): void {
    clearInterval(this.timer)
    this.socket.close()
    this.listener = ''
    this.clearLive()
  }
  private clearLive(): void {
    this.stopShare()
    this.refreshCounter++
    clearTimeout(this.expire)
    this.visitors=[]
    this.dismissRoster()
    this.room = undefined
    this.author=undefined
    this.unread=0
    this.editing=false
    this.dots = []
    this.chosen = []
    this.selecting = false
    this.lines = []
    this.nearbySerial++
    clearTimeout(this.nearJob)
    this.showCell=false
    this.selectedTeams=[]
    this.nearbyData=[]
    this.nearby = []
  }
  private async load(): Promise<void> {
    if (!this.active || !this.placeId) return
    this.disconnect()
    if (this.place?.id!==this.placeId) {
      this.selectedVersion=''
      this.manual=false
      this.routes=[]
      this.strokes=[]
      this.place=undefined
      this.detailsCache.clear()
      this.tracks=new LiveTracks([],undefined,'')
      if (this.live) {
        const saved=returning
        returning=undefined
        if (saved && saved.owner===api.userId && saved.place===this.placeId && saved.until>Date.now()) {
          this.selectedVersion=saved.version
          this.routeVisibility=new LiveRouteVisibility(false,saved.routes)
          this.autoSelect=false
          this.showComments=saved.comments
          this.showPeople=saved.people
          this.showTeams=saved.teams
          this.satellite=saved.satellite
          this.hybrid=saved.hybrid
        } else {
          this.routeVisibility=new LiveRouteVisibility(!!api.token && !api.guest)
          this.autoSelect=true
        }
        this.showRoutes=this.routeVisibility.visible
        clearTimeout(this.previewJob)
        if(this.routeVisibility.pending){
          this.previewJob=setTimeout(()=>{
            if(!this.active || !this.routeVisibility.pending)return
            this.routeVisibility.preview()
            this.showRoutes=this.routeVisibility.visible
          },1000)
        }
      }
    }
    const serial = ++this.request
    this.note = ''
    this.marked = bookmarks().some((p: Place) => p.id === this.placeId)
    this.routePage()
    try {
      const places = JSON.parse(await api.get('hiking/spatial-catalog/?destinations=' + this.placeId)) as Page<Place>
      if (serial !== this.request) return
      const p = places.items[0]
      if (!p) throw new Error('地点不可用')
      this.place = p
      this.region = p.region_code
      if (this.live) this.updateTracks(!this.manual)
      else if (!this.strokes.length) this.camera = fit([], centerOf(p))
      if (this.live) {
        if (api.token && !api.guest) {
          this.livePage()
          this.timer = setInterval(() => this.livePage(), 15000)
        }
      } else {
        this.regions()
        if (p.forecast_available) this.forecast()
      }
    } catch (_) {
      if (serial === this.request) this.note = '地点不可用，点击重试'
    }
  }
  private async regions(): Promise<void> {
    try {
      const response = JSON.parse(await api.get('hiking/regions/?limit=100')) as Page<Region>
      const found = response.items.find((r: Region) => r.region_code === this.place?.region_code)
      if (found) this.region = found.name
    } catch (_) {}
  }
  private async routePage(): Promise<void> {
    const serial = ++this.routeSerial
    this.loadingRoutes=true
    this.note=''
    const relation = ['all', 'start', 'via', 'end'][this.relation]
    const center = this.place ? centerOf(this.place) : undefined
    let path = 'hiking/destinations/' + this.placeId + '/routes/?limit=100&relation=' + relation
    if (this.relation === 4 && center) {
      path = 'hiking/routes/nearby/?lat=' + center.lat + '&lon=' + center.lon + '&radius_m=20000&limit=100'
    }
    try {
      const response = JSON.parse(await api.get(path)) as Page<Trail>
      if (serial !== this.routeSerial) return
      this.routes = response.items
      if (this.live) {
        let cursor=response.next_cursor
        const visited=new Set<string>()
        while (cursor && !visited.has(cursor)) {
          visited.add(cursor)
          const more=JSON.parse(await api.get(path+'&cursor='+encodeURIComponent(cursor))) as Page<Trail>
          if (serial!==this.routeSerial) return
          this.routes=this.routes.concat(more.items)
          cursor=more.next_cursor
        }
        if (!this.currentPage()) this.selectedVersion=''
        if (this.autoSelect && this.routes.length===1) this.selectedVersion=this.routes[0].version_id
        this.autoSelect=false
        this.updateTracks(!this.manual)
        this.detail()
      } else {
        this.strokes = paths(this.routes)
        this.camera = fit(this.strokes, center, 310, 164)
      }
    } catch (_) {
      if (serial === this.routeSerial) {
        this.note = '线路加载失败，点击重试'
        if (this.live) this.updateTracks(!this.manual)
      }
    } finally { if (serial===this.routeSerial) this.loadingRoutes=false }
  }
  private async forecast(): Promise<void> {
    this.forecastFailed = false
    const url = 'hiking/destinations/' + this.placeId + '/forecast/'
    try {
      const result = JSON.parse(await api.get(url + '?hourly=1')) as Page<Day>
      this.days = result.items
    } catch (_) {
      try { this.days = (JSON.parse(await api.get(url)) as Page<Day>).items }
      catch (_) { this.forecastFailed = true }
    }
  }
  private async livePage(): Promise<void> {
    const roomId = this.place?.room_id
    const serial = ++this.refreshCounter
    const owner = api.userId
    if (!roomId || !this.foreground || !this.active || !api.token || api.guest) return
    const path = IM + 'rooms/' + roomId + '/'
    try {
      const room = JSON.parse(await api.get(path)) as MapRoom
      const page = JSON.parse(await api.get(path + 'messages/?limit=50')) as Messages
      if (serial !== this.refreshCounter || owner !== api.userId) return
      if (page.visibility_revision !== room.visibility_revision) { this.clearLive(); return }
      if (room.room_id!==roomId) {this.clearLive();return}
      this.room = room
      this.delayed=false
      this.unread=page.unread_count || 0
      this.lines = page.items.filter((msg: Message) => msg.room_id === roomId &&
        !['withdrawn', 'revoked', 'system'].includes(msg.kind))
        .sort((a: Message, b: Message) => Number(a.publish_seq) - Number(b.publish_seq)).slice(-50)
      this.socket.watermark = page.watermark
      const key = roomId + '/' + room.visibility_revision
      if (this.listener !== key) {
        this.listener = key
        this.socket.open(roomId, room.visibility_revision, (revoked: boolean) => {
          if (revoked) this.disconnect()
          else this.livePage()
        })
      }
      const views: Pin[] = []
      const visitors:Visitor[]=[]
      let snapshotReady=false
      let next = Date.now() + 30000
      if (this.showPeople) {
        try {
          const snapshot = JSON.parse(await api.get(path + 'avatar-shares/')) as Page<Visitor>
          snapshot.items.forEach((v: Visitor) => {
            const end = Date.parse(v.expires_at)
            if (end > Date.now() && valid(v.center?.lat, v.center?.lon)) {
              next = Math.min(next, end)
              const mine = this.lease.owns(v.session_id) || v.author.id===owner
              const pin = new Pin('user:' + v.author.id, v.author.name, v.center, mine ? '#2ABA59' : '#FFFFFF', v.author.avatar_url)
              pin.mine = mine
              const outfit = v.look ?? v.author.avatar_look as Look|undefined
              if (outfit) {
                pin.outfit = normalized(outfit)
                pin.style = pin.outfit.style
              }
              pin.expires = end
              views.push(pin)
              visitors.push(v)
            }
          })
          snapshotReady=true
        } catch (_) {}
      }
      if (serial !== this.refreshCounter || owner !== api.userId) return
      if(this.routeVisibility.pending && this.showPeople && snapshotReady){
        clearTimeout(this.previewJob)
        this.routeVisibility.receive(views,Date.now())
        this.showRoutes=this.routeVisibility.visible
      }
      this.visitors=this.showPeople?visitors:[]
      this.dots = this.showPeople ? views : []
      if (this.selecting && !this.selection().length) this.dismissRoster()
      else if (this.selecting) this.refreshMember()
      clearTimeout(this.expire)
      this.scheduleExpiry(next)
      if (this.showTeams) this.teamsNear()
    } catch (_) {
      if (serial === this.refreshCounter) {this.clearLive();this.delayed=true}
    }
  }
  private scheduleExpiry(next:number):void {
    clearTimeout(this.expire)
    this.expire=setTimeout(()=>{
      const now=Date.now()
      this.dots=this.dots.filter((p:Pin)=>p.expires>now)
      this.nearby=this.nearby.filter((p:Pin)=>p.expires>now)
      this.visitors=this.visitors.filter((v:Visitor)=>Date.parse(v.expires_at)>now)
      if (this.selecting && !this.selection().length) this.dismissRoster()
      else if (this.selecting) this.refreshMember()
      const remaining=this.dots.concat(this.nearby).map((p:Pin)=>p.expires)
      if (remaining.length) this.scheduleExpiry(Math.min(...remaining))
    },Math.max(0,next-Date.now()))
  }
  private async teamsNear(): Promise<void> {
    clearTimeout(this.nearJob)
    const key=++this.nearbySerial
    if (!this.active || !this.foreground || !this.showTeams || !api.token || api.guest) return
    if (this.fieldHeight*360/this.camera.scale()>=1) {this.nearby=[];return}
    const owner=api.userId
    try {
      const page = JSON.parse(await api.get(IM + 'plan-live/nearby/?lat=' + this.camera.lat.toFixed(2) +
        '&lon=' + this.camera.lon.toFixed(2))) as Page<MapTeam>
      if (this.nearbySerial!==key || owner!==api.userId || !this.active || !this.showTeams) return
      const now = Date.now()
      this.nearbyData = page.items.filter((t: MapTeam) => Date.parse(t.expires_at) > now &&
        Date.parse(t.sampled_at) > now - 1800000 && Date.parse(t.sampled_at) <= now + 10000 && valid(t.lat, t.lon))
      this.nearby = this.nearbyData.map((t:MapTeam)=>{
          const age=Math.floor((now-Date.parse(t.sampled_at))/60000)
          const suffix=age>=2?age+' 分钟前更新':t.location_source==='member'?'队员位置':''
          const pin=new Pin('team:'+t.plan_id,t.title+(suffix?'\n'+suffix:''),new Point(t.lat,t.lon),'#5856D6')
          pin.expires=Math.min(Date.parse(t.expires_at),Date.parse(t.sampled_at)+1800000)
          return pin
        })
      const remaining=this.dots.concat(this.nearby).map((p:Pin)=>p.expires)
      if (remaining.length) this.scheduleExpiry(Math.min(...remaining))
    } catch (_) { if(this.nearbySerial===key)this.nearby=[] }
  }
  private openCell(key:string):void {
    const ids=this.nearby.filter((pin:Pin)=>teamCell(pin)===key && pin.expires>Date.now()).map((pin:Pin)=>pin.id)
    this.selectedTeams=this.nearbyData.filter((team:MapTeam)=>ids.includes('team:'+team.plan_id))
    this.showCell=this.selectedTeams.length>0
  }
  private available(team:MapTeam):boolean {
    return this.nearby.some((pin:Pin)=>pin.id==='team:'+team.plan_id && pin.expires>Date.now())
  }
  private refreshed(team:MapTeam):MapTeam {
    return this.nearbyData.find((row:MapTeam)=>row.plan_id===team.plan_id)??team
  }
  @Builder
  private nearbyMenu(){
    Column({space:10}){
      Row(){
        Text('附近队伍').fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1)
        Glass({name:'close',label:'关闭',diameter:38,action:()=>{this.showCell=false}})
      }.width('100%')
      List(){
        ForEach(this.selectedTeams,(team:MapTeam)=>{
          ListItem(){
            NearbyCard({team:this.refreshed(team),available:this.available(team),enter:(id:string)=>{
              this.showCell=false
              this.leave('teamChat',id)
            }})
          }
        },(team:MapTeam)=>team.plan_id)
      }.layoutWeight(1).width('100%').divider({strokeWidth:.5,color:'#19000000'})
    }.padding(20).height('100%').width('100%')
  }
  private selection():Pin[] {
    if (this.author) return [this.author]
    return this.dots.filter((p:Pin) => this.chosen.includes(p.id) && p.expires > Date.now())
      .sort((a:Pin,b:Pin) => a.label.localeCompare(b.label))
  }
  private selectMember(key:string):void {
    const found=this.mapPins().find((p:Pin)=>p.id===key)
    this.dismissRoster()
    this.chosen = found?.members ?? []
    this.selecting = this.selection().length > 0
    if (this.selecting) this.refreshMember()
  }
  private async talk(person:Pin):Promise<void> {
    if (person.mine || this.contacting || !this.selecting || !this.place?.room_id || person.expires <= Date.now()) return
    const owner = api.userId
    const room = this.place.room_id
    this.contacting = true
    try {
      const info = JSON.parse(await api.get(IM+'rooms/'+room+'/authors/'+person.id.slice(5)+'/card/')) as ContactInfo
      if (!this.active || !this.selecting || owner !== api.userId || person.expires <= Date.now()) return
      if (!info.contact_token) { say('当前无法发起私聊'); return }
      const direct = JSON.parse(await api.post(IM+'direct/',JSON.stringify({contact_token:info.contact_token}))) as ChatInfo
      if (!direct.room_id || !this.active || !this.selecting || owner !== api.userId) return
      this.selecting = false
      this.leave('chat',direct.room_id)
    } catch (e) { say(errorLabel(e as Error)) }
    finally { this.contacting = false }
  }
  private selectedPerson():Pin|undefined {
    const rows=this.selection()
    return rows.length===1 ? rows[0] : rows.find((p:Pin)=>p.id===this.memberID)
  }
  private visitor(person:Pin):Visitor|undefined {
    return this.visitors.find((v:Visitor)=>'user:'+v.author.id===person.id && Date.parse(v.expires_at)>Date.now())
  }
  private resetMember():void {
    this.inspection++
    this.memberID=''
    this.markerID=''
    this.following=false
    this.activity=new MemberActivity()
    if (this.beforeFollow) this.camera=this.beforeFollow
    this.beforeFollow=undefined
  }
  private dismissRoster():void {
    this.selecting=false
    this.chosen=[]
    this.author=undefined
    this.resetMember()
  }
  private async refreshMember():Promise<void> {
    const person=this.selectedPerson()
    const visitor=person ? this.visitor(person) : undefined
    if (!person || person.mine || !visitor || !this.foreground || !this.selecting) {
      this.resetMember()
      return
    }
    if (this.activity.sid && this.activity.sid!==visitor.session_id) {
      this.resetMember()
      this.memberID=person.id
    }
    if (this.following) this.focusMember(person)
    const owner=api.userId
    const seq=++this.inspection
    const current=():boolean=>seq===this.inspection && this.active && this.selecting && this.foreground &&
      api.userId===owner && !!api.token && !api.guest && this.selectedPerson()?.id===person.id &&
      this.visitor(person)?.session_id===visitor.session_id
    try {
      const next=await snapshot(visitor.session_id,getContext(this).cacheDir,this.activity,current)
      if (!current()) return
      this.activity=next
      if (!next.track.length) this.following=false
      if (!next.markers.some(m=>m.id===this.markerID)) this.markerID=''
    } catch (_) {
      if (!current()) return
      const failure=new MemberActivity()
      failure.failed=true
      this.activity=failure
      this.following=false
      this.markerID=''
    }
  }
  private focusMember(person:Pin):void {
    if (!this.beforeFollow) this.beforeFollow=this.camera
    this.manual=true
    this.camera=new Frame(person.point.lat,person.point.lon,Math.max(this.camera.zoom,15)).shift(0,-76)
  }
  private async profile(person:Pin):Promise<void> {
    if (person.mine) {this.leave('publicProfile','');return}
    if (!this.place?.room_id || this.contacting) return
    const owner=api.userId
    this.contacting=true
    try {
      const info=JSON.parse(await api.get(IM+'rooms/'+this.place.room_id+'/authors/'+person.id.slice(5)+'/card/')) as ContactInfo
      if (!this.active || !this.foreground || owner!==api.userId || this.selectedPerson()?.id!==person.id) return
      if (info.public_id) this.leave('people',info.public_id)
      else say('对方暂未公开个人资料')
    } catch (_) {if(this.active) say('暂时无法查看个人资料')}
    finally {this.contacting=false}
  }
  private age(person:Pin):string {
    const seconds=Math.floor((Date.now()-Date.parse(this.visitor(person)?.sampled_at||''))/1000)
    return !Number.isFinite(seconds)?'':seconds<1?'刚刚':seconds<60?seconds+' 秒前':Math.floor(seconds/60)+' 分钟前'
  }
  private elapsed(seconds:number):string {
    const h=Math.floor(seconds/3600)
    const m=Math.floor(seconds/60)%60
    return [h,m,Math.floor(seconds)%60].map((part:number)=>String(part).padStart(2,'0')).join(':')
  }
  @Builder
  private identity(p:Pin) {
    Row({space:11}) {
      Portrait({url:p.avatar || '',name:p.label,lookIndex:p.style,outfit:p.outfit,diameter:46})
      Column({space:4}) {
        Row({space:5}) {
          Text(p.label).fontSize(17).fontWeight(FontWeight.Bold).maxLines(1).flexShrink(1)
          FieldIcon({symbol:'next',side:12,color:secondary})
        }
        Text(this.author?'现场聊天':p.mine?'我 · 正在共享位置':this.visitor(p)?.label || (this.place?.name||'地点')+'附近')
          .fontSize(12).fontColor(secondary).maxLines(1)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').height(52)
  }
  @Builder
  private metric(name:string,value:string) {
    Column({space:4}) {
      Text(value).fontSize(16).minFontSize(11).maxFontSize(16).maxLines(1).fontWeight(FontWeight.Bold)
      Text(name).fontSize(12).fontColor(secondary)
    }.layoutWeight(1).padding({top:8,bottom:8}).backgroundColor('#0E00634D').borderRadius(12)
  }
  @Builder
  private memberCard(person:Pin) {
    Row({space:8}) {
      if (this.selection().length>1) {
        Glass({name:'back',label:'名单',diameter:34,action:()=>this.resetMember()})
      }
      Column(){this.identity(person)}.layoutWeight(1).onClick(()=>this.profile(person)).id('live.person.profile')
      if (this.activity.stats) {
        Text(this.activity.stats.status==='paused'?'已暂停':'徒步中').fontSize(12).fontWeight(FontWeight.Bold).fontColor(ink)
      }
      Glass({name:'close',label:'关闭现场信息',diameter:34,action:()=>this.dismissRoster()})
    }.width('100%')
    if (this.markerID) {
      ForEach(this.activity.markers.filter((m:Marker)=>m.id===this.markerID),(m:Marker)=>{
        Row() {
          Text(m.title).fontSize(16).fontWeight(FontWeight.Bold).maxLines(1).layoutWeight(1)
          Text('返回数据').fontColor(ink).onClick(()=>{this.markerID=''})
        }.height(38).width('100%')
        if (m.note) {Text(m.note).fontSize(14).maxLines(3).width('100%')}
        if (m.photos.length) {
          Swiper() {
            ForEach(m.photos,(id:string)=>{MarkerImage({session:this.activity.sid,photo:id})},(id:string)=>id)
          }.width('100%').height(174).loop(false).indicator(m.photos.length>1)
        }
      },(m:Marker)=>JSON.stringify(m))
    } else if (this.activity.stats) {
      Row({space:6}) {
        this.metric('距离 km',(this.activity.stats.distance/1000).toFixed(2))
        this.metric('时长',this.elapsed(this.activity.stats.seconds))
        this.metric('爬升 m',String(Math.round(this.activity.stats.ascent)))
        this.metric('海拔 m',this.activity.stats.altitude==null?'—':String(Math.round(this.activity.stats.altitude)))
      }.width('100%')
      if (this.activity.stats.route) {Text(this.activity.stats.route).width('100%').maxLines(1).fontSize(15)}
    }
    Row({space:10}) {
      Text(this.activity.failed?'暂时无法获取徒步信息':this.activity.stats?'最近更新 '+this.age(person):
        this.author?'':('仅共享位置   '+this.age(person))).fontColor(secondary).fontSize(13).layoutWeight(1).maxLines(2)
      if (this.activity.track.length) {
        Button(this.following?'停止跟随':'跟随位置').fontSize(14).height(36).fontColor(ink).backgroundColor('#1600634D')
          .onClick(()=>{this.following=!this.following;if(this.following) this.focusMember(person)})
      }
      if (!person.mine) {
        Button('私聊').fontSize(14).height(36).backgroundColor(ink).enabled(!this.contacting).onClick(()=>this.talk(person))
      }
    }.width('100%')
  }
  @Builder
  private roster() {
    Column({space:8}) {
      Stack() { Row().width(38).height(4).borderRadius(2).backgroundColor('#45828288') }
        .width('100%').height(20).gesture(PanGesture({direction:PanDirection.Vertical,distance:3})
          .onActionEnd((e:GestureEvent)=>{if (e.offsetY>48 || e.velocityY>980) this.dismissRoster()}))
      if (this.selectedPerson()) {
        this.memberCard(this.selectedPerson()!)
      } else {
        Row() {
          Text('附近 · '+this.selection().length+' 人').fontSize(17).fontWeight(FontWeight.Bold).layoutWeight(1)
          Glass({name:'close',label:'关闭现场信息',diameter:34,action:()=>this.dismissRoster()})
        }.width('100%')
        List({space:10}) {
          ForEach(this.selection(),(p:Pin) => {
            ListItem() {
              Row() {
                Column(){this.identity(p)}.layoutWeight(1)
                Text(this.age(p)).fontSize(12).fontColor(secondary)
              }.width('100%').onClick(()=>{this.memberID=p.id;this.refreshMember()})
            }
          },(p:Pin) => JSON.stringify(p))
        }.height(Math.min(245,this.selection().length*62)).width('100%')
      }
    }.padding({left:17,right:17,bottom:14}).width('100%').constraintSize({maxWidth:540})
      .borderRadius(28).backgroundColor(Color.White).shadow({radius:14,color:'#26000000',offsetY:4})
      .transition(TransitionEffect.translate({y:140}).combine(TransitionEffect.OPACITY))
  }
  private chat(): void {
    if (!api.token || api.guest) this.navigate('login', '')
    else if (this.place?.room_id) this.leave('chat', this.place.room_id)
    else say('该地点尚未开放聊天室')
  }
  private togglePeople(value:boolean):void {
    if (this.showPeople===value) return
    this.showPeople=value
    if (!value) {this.dots=[];this.visitors=[];this.dismissRoster()}
    this.livePage()
  }
  private toggleTeams(value:boolean):void {
    if (this.showTeams===value) return
    if (!api.token || api.guest) {this.layers=false;this.navigate('login','');return}
    this.showTeams=value
    if (value) this.teamsNear()
    else {this.nearbySerial++;this.nearby=[];this.showCell=false}
  }
  private toggleTracks(value:boolean):void {
    clearTimeout(this.previewJob)
    this.routeVisibility.choose(value)
    this.getUIContext().animateTo({duration:200,curve:Curve.EaseInOut},()=>{this.showRoutes=value})
    if (value) this.detail()
  }
  private currentPage():number {
    return this.routes.findIndex((t:Trail)=>t.version_id===this.selectedVersion)+1
  }
  private choosePage(index:number):void {
    const id=this.routes[index-1]?.version_id || ''
    if (id===this.selectedVersion) return
    if(this.routeVisibility.pending || !this.showRoutes)this.toggleTracks(true)
    this.selectedVersion=id
    this.myFix=undefined
    this.manual=false
    this.updateTracks(true)
    this.detail()
  }
  private updateTracks(move:boolean):void {
    this.tracks=new LiveTracks(this.routes,this.place,this.selectedVersion,this.detailsCache.get(this.selectedVersion))
    if (move) this.camera=this.tracks.camera(this.place,this.fieldWidth,this.fieldHeight,this.keyboardOpen)
  }
  private detail():void {
    clearTimeout(this.detailJob)
    this.retryTrack=false
    const route=this.routes[this.currentPage()-1]
    if (!route || this.detailsCache.has(route.version_id)) return
    // Fixtures and illustrative trails ship display geometry inline. They
    // must not request navigable geometry, nor suggest a navigation retry.
    if (route.demo && route.geometry) return
    const request=this.request
    this.detailJob=setTimeout(async()=>{
      try {
        const version=route.geometry_object ? route : JSON.parse(await api.get(
          'hiking/route-versions/'+route.version_id+'/')) as Trail
        if (version.id!==route.id || version.version_id!==route.version_id) throw new Error('线路版本不符')
        const geometry=version.geometry_object ? await displayGeometry(version) : version.geometry
        if (!geometry) throw new Error('缺少线路轨迹')
        decodeLines(geometry)
        if (request!==this.request || !this.active || route.version_id!==this.selectedVersion) return
        this.detailsCache.set(route.version_id,geometry)
        if (this.detailsCache.size>3) this.detailsCache.delete(Array.from(this.detailsCache.keys())[0])
        this.updateTracks(false)
      } catch (_) {
        if (this.active && request===this.request && route.version_id===this.selectedVersion) this.retryTrack=true
      }
    },120)
  }
  private activePerson():Pin|undefined {
    if (!this.selecting || !this.showPeople || this.author) return undefined
    return this.selectedPerson()
  }
  private activeLook():Look {
    const person=this.activePerson()
    if (person?.outfit) return person.outfit
    const fallback=new Look(2)
    fallback.gear=2
    return fallback
  }
  private mapPins():Pin[] {
    const selected=this.activePerson()?.id
    const pins=this.showPeople ? clusterVisitors(this.dots.filter((p:Pin)=>p.id!==selected),this.camera) : []
    if (this.myFix) pins.push(new Pin('current','我的位置',this.myFix,'#007AFF'))
    const marks=this.showRoutes ? this.tracks.pins : this.tracks.pins.filter((p:Pin)=>p.id!=='start' && p.id!=='end')
    return nearbyBadges(this.nearby,Date.now()).concat(pins).concat(marks).concat(this.activity.pins())
  }
  private async locate():Promise<void> {
    if (this.locating) return
    const request=this.request
    this.locating=true
    try {
      const ctx=getContext(this) as common.UIAbilityContext
      const access=await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(ctx,
        ['ohos.permission.APPROXIMATELY_LOCATION','ohos.permission.LOCATION'])
      if (!this.active || request!==this.request || !this.foreground) return
      this.denied=!access.authResults.includes(0)
      if (this.denied) {this.locationError=true;return}
      const fix=await geoLocationManager.getCurrentLocation()
      if (request!==this.request || !this.active || !this.foreground) return
      if (!valid(fix.latitude,fix.longitude)) throw new Error('定位暂不可用')
      this.myFix=new Point(fix.latitude,fix.longitude)
      this.manual=true
      const scale=this.fieldWidth*40075016.69*Math.cos(fix.latitude*Math.PI/180)/1100
      this.camera=new Frame(fix.latitude,fix.longitude,Math.min(18,Math.log2(scale/256)))
    } catch (_) { if (this.active && request===this.request) this.locationError=true }
    finally { this.locating=false }
  }
  private recenter():void {
    this.myFix=undefined
    this.manual=false
    this.updateTracks(true)
  }
  private viewAuthor(person:Person):void {
    const v=new Pin('user:'+person.id,person.name,new Point(0,0),ink,person.avatar_url)
    v.style=person.avatar_look?.style??-1
    v.expires=Number.MAX_SAFE_INTEGER
    this.author=v
    this.selecting=true
  }
  private record():void {
    const route=this.showRoutes ? this.routes[this.currentPage()-1] : undefined
    if (session.hike || !route) {this.leave('recording','');return}
    if (!route.demo) {this.leave('recording',route.id);return}
    this.getUIContext().showAlertDialog({title:'示意线路不可用于实地参考',message:'是否改为自由记录徒步？',
      primaryButton:{value:'取消',action:()=>{}},
      secondaryButton:{value:'自由记录',action:()=>this.leave('recording','')}})
  }
  private directions(p: Place): void {
    const point = centerOf(p)
    if (!point) return
    const uri = 'geo:' + point.lat + ',' + point.lon + '?q=' + point.lat + ',' + point.lon +
      '(' + encodeURIComponent(p.name) + ')'
    const ctx = getContext(this) as common.UIAbilityContext
    ctx.startAbility({ action: 'ohos.want.action.viewData', uri: uri }).catch(() => {
      this.copy(p.name + '  ' + point.lat + ', ' + point.lon + ' (WGS84)')
    })
  }
  private copy(value: string): void {
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value))
      .then(() => say('已复制地点信息')).catch(() => say('复制失败'))
  }

  @Builder
  private weatherPanel() {
    if (this.forecastFailed) {
      Text('天气暂时不可用，重试').fontColor(secondary).onClick(() => this.forecast())
    } else if (this.days.length) {
      Text('天气预报').fontWeight(FontWeight.Bold).fontSize(22).margin({ top: 18, bottom: 12 })
      Row() {
        ForEach(this.days, (d: Day, i: number) => {
          Column({ space: 8 }) {
            Text(d.date.slice(5)).fontSize(12).fontColor(this.selected === i ? Color.White : ink)
            Text(weather(d.code)).fontSize(14).fontColor(this.selected === i ? Color.White : ink)
            Text(d.high + '°').fontSize(14).fontColor(this.selected === i ? Color.White : ink)
            Text(d.low + '°').fontSize(13).fontColor(this.selected === i ? Color.White : secondary)
          }.layoutWeight(1).padding({ top: 10, bottom: 10 }).borderRadius(14)
            .backgroundColor(this.selected === i ? ink : Color.Transparent).onClick(() => { this.selected = i })
        })
      }.width('100%')
      Text('日出 ' + this.days[this.selected].sunrise + '   日落 ' + this.days[this.selected].sunset)
        .margin({ top: 10, bottom: 10 }).fontSize(14)
      Scroll() {
        Row({ space: 14 }) {
          ForEach(this.days[this.selected].hours ?? [], (h: Hour) => {
            Column({ space: 6 }) {
              Text(h.time).fontSize(13).fontColor(secondary)
              Text(h.temperature + '°').fontSize(15)
              Text(weather(h.code)).fontSize(14)
              if (h.rain_percent != null) { Text(h.rain_percent + '%').fontSize(13).fontColor('#1663B0') }
              if (h.wind_ms != null) { Text(h.wind_ms + ' m/s').fontSize(12).fontColor(secondary) }
            }
          })
        }
      }.scrollable(ScrollDirection.Horizontal)
      Text('地点预报 · 数据来源 Open-Meteo').fontColor(secondary).fontSize(12).margin({ top: 9 })
    }
  }
  @Builder
  private guide(p: Place) {
    if (p.guide?.photos?.length) {
      Swiper() {
        ForEach(p.guide.photos, (url: string) => {
          Image(url).width('100%').height(225).objectFit(ImageFit.Cover).borderRadius(18)
        })
      }.height(225).margin({ top: 20 })
    }
    Column({ space: 10 }) {
      if (p.summary) { Text(p.summary).fontSize(16).lineHeight(24) }
      if (p.guide?.highest_elevation_m) { Text('最高海拔  ' + p.guide.highest_elevation_m + ' m') }
      if (p.guide?.season) { Text('推荐季节').fontWeight(FontWeight.Bold); Text(p.guide.season).lineHeight(23) }
      if (p.guide?.transport) { Text('交通').fontWeight(FontWeight.Bold); Text(p.guide.transport).lineHeight(23) }
      ForEach((p.guide?.sights ?? []).concat(p.guide?.services ?? []), (w: Landmark) => {
        Text(w.name).fontWeight(FontWeight.Medium)
        if (w.photo_url) { Image(w.photo_url).width('100%').height(170).borderRadius(14).objectFit(ImageFit.Cover) }
        if (w.description) { Text(w.description).lineHeight(22).fontSize(15) }
      })
      ForEach(p.guide?.updates ?? [], (update: Update) => {
        Text(update.date + '   ' + update.title).fontWeight(FontWeight.Medium)
        if (update.body) { Text(update.body).lineHeight(22).fontSize(15) }
      })
    }.alignItems(HorizontalAlign.Start).margin({ top: 22, bottom: 28 })
  }
  @Builder
  private aboutSheet() {
    if (this.place) {
      Column() {
        Row() {
          Text(this.place.name).fontSize(21).fontWeight(FontWeight.Bold).layoutWeight(1)
          Text('完成').fontColor(ink).padding(8).onClick(() => { this.showAbout = false })
        }.height(56)
        Scroll() {
          Column() {
            Text(this.region).fontColor(secondary)
            this.guide(this.place)
          }.alignItems(HorizontalAlign.Start).width('100%')
        }.layoutWeight(1).align(Alignment.Top)
      }.width('100%').height('100%').padding(18)
    }
  }
  @Builder
  private gallerySheet() {
    if (this.place) {
      Column() {
        Row() {
          Text((this.galleryIndex+1)+' / '+placePhotos(this.place).length).fontWeight(FontWeight.Bold).layoutWeight(1)
          Text('完成').fontColor(ink).padding(10).onClick(() => { this.galleryOpen = false })
        }.height(58).padding({left:16,right:16})
        Swiper() {
          ForEach(placePhotos(this.place),(url:string) => {
            Image(url).height('100%').width('100%').objectFit(ImageFit.Contain)
          },(url:string) => url)
        }.layoutWeight(1).width('100%').loop(false).indicator(false).onChange((i:number) => { this.galleryIndex = i })
      }.width('100%').height('100%')
    }
  }
  @Builder
  private details(p: Place) {
    Stack({ alignContent: Alignment.Top }) {
      Scroll(this.pageScroll) {
        Column() {
          Stack({alignContent:Alignment.BottomEnd}) {
            Stack() {
              TrailMap({ frame: this.camera, strokes: this.strokes, interactive: false, creditInset:44 })
            }.width('100%').height('100%').onClick(() => this.navigate('live', this.placeId))
            if (placePhotos(p).length) {
              Image(placePhotos(p)[0]).width(85).height(70).objectFit(ImageFit.Cover)
                .border({color:Color.White,width:2}).borderRadius(15).margin({right:14,bottom:40})
                .accessibilityText('地点相册').onClick(() => { this.galleryIndex = 0; this.galleryOpen = true })
                .bindSheet($$this.galleryOpen,this.gallerySheet(),{height:SheetSize.LARGE})
            }
          }.height(278).width('100%')
          Column() {
            Row() {
              Column({ space: 4 }) {
                Text(p.name).fontSize(33).fontWeight(FontWeight.Bold).accessibilityText(p.name+'，地点介绍与周边').id('place.info')
                  .onClick(() => { this.showAbout = true })
                  .bindSheet($$this.showAbout,this.aboutSheet(),{height:SheetSize.LARGE})
                Text(this.region + (p.guide?.highest_elevation_m != null ? ' · 最高海拔 '+p.guide.highest_elevation_m+' m' : ''))
                  .fontColor(secondary).fontSize(15)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              if (centerOf(p)) {
                Row({ space: 8 }) {
                  Glyph({ name: 'location', filled: true, diameter: 16 })
                  Text('到这去').fontColor(ink).fontSize(15).fontWeight(FontWeight.Medium)
                }.backgroundColor('#D6DFD9').padding({ left: 13, right: 13, top: 7, bottom: 7 })
                  .borderRadius(22).onClick(() => this.directions(p))
              }
            }.width('100%')
            Outings({place:p,navigate:this.navigate})
            Row() {
              Text('徒步线路').fontWeight(FontWeight.Bold).fontSize(27)
              Blank()
              Text(this.all ? '收起  ⌃' : '全部 ' + (p.published_route_count || this.routes.length) + ' 条  ›')
                .fontSize(15).fontColor(ink).onClick(() => {
                  this.all = !this.all
                  if (!this.all) { this.relation = 0; this.routePage() }
                })
            }.margin({ top: 20, bottom: 8 }).width('100%')
            if (this.all) {
              Row() {
                ForEach(['全部', '起点', '途经', '终点', '附近'], (text: string, i: number) => {
                  Text(text).fontColor(this.relation === i ? Color.White : ink).fontSize(14)
                    .backgroundColor(this.relation === i ? ink : '#EFF3EF').borderRadius(20)
                    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                    .onClick(() => { this.relation = i; this.routePage() })
                })
              }.justifyContent(FlexAlign.SpaceBetween).width('100%')
            }
            ForEach(this.all ? this.routes : this.routes.slice(0, 3), (r: Trail, i: number) => {
              RouteRow({ trail: r, index: i, navigate: this.navigate })
            }, (t: Trail) => t.version_id)
            if (!this.routes.length && !this.note) {
              Text(this.relation === 0 ? '这里暂时没有公开线路。' : '没有符合此条件的公开线路。').fontColor(secondary).margin(12)
              if (centerOf(p) && this.relation !== 4) {
                Text('查看附近起点').fontColor(ink).padding(8).onClick(() => { this.all=true; this.relation=4; this.routePage() })
              }
            }
            if (this.note) { Text(this.note).fontColor(secondary).onClick(() => this.load()) }
            Text('现场地图  ›').fontColor(ink).height(54).onClick(() => this.navigate('live', this.placeId))
            this.weatherPanel()
            this.guide(p)
          }.margin({ top: -28 }).padding(18).borderRadius({ topLeft: 26, topRight: 26 })
            .width('100%').backgroundColor(Color.White).alignItems(HorizontalAlign.Start)
        }.width('100%')
      }.width('100%').height('100%').scrollBar(BarState.Off)
        .onDidScroll(() => {
          const compact = this.pageScroll.currentOffset().yOffset > 200
          if (this.compactBar !== compact) this.compactBar = compact
        })
      Row() {
        Glass({ action: () => this.navigate('back', '') })
        if (this.compactBar) {
          Text(p.name).fontSize(17).fontWeight(FontWeight.Bold).layoutWeight(1).maxLines(1)
            .textAlign(TextAlign.Center).padding({left:50})
        } else { Blank() }
        Row() {
          Stack() { Glyph({ name: 'share', diameter: 22 }) }.height(46).width(50).accessibilityText('复制地点信息')
            .onClick(() => this.copy(p.name + '\n' + this.region + '\n' + (p.summary ?? '') + (centerOf(p) ? '\nhttps://maps.apple.com/?ll='+p.center_lat+','+p.center_lon : '')))
          Stack() { Glyph({ name: 'heart', diameter: 22, filled: this.marked }) }.height(46).width(50)
            .accessibilityText(this.marked ? '取消收藏' : '收藏地点').onClick(() => {
              try { this.marked = togglePlace(p) } catch (_) { say('更新失败') }
            })
        }.width(104).backgroundColor('#B9FFFFFF').backgroundBlurStyle(BlurStyle.COMPONENT_THIN).borderRadius(26)
      }.width('100%').padding({ top: 60, left: 16, right: 16, bottom:8 })
        .backgroundColor(this.compactBar ? '#F8FFFFFF' : Color.Transparent).hitTestBehavior(HitTestMode.Transparent)
    }.width('100%').height('100%')
  }
  @Builder
  private liveMenu() {
    Menu() {
      MenuItem({ content: '队伍' }).onClick(() => this.leave('findTeams', this.placeId))
      MenuItem({ content: '地点详情' }).onClick(() => this.leave('place', this.placeId))
      if (this.sharing) {
        MenuItem({ content: '停止共享位置' }).onClick(() => this.stopShare())
      } else {
        if (this.room?.capabilities.includes('avatar')) {
          MenuItem({ content: '共享我的位置' }).onClick(()=>{this.minutes=0;this.sharePanel=true})
        }
        if (this.room?.capabilities.includes('presence')) {
          MenuItem({ content: '参与匿名统计' }).onClick(() => this.ask(false))
        }
      }
      MenuItem({ content: '显示附近队伍' }).selected(this.showTeams).selectIcon(true)
        .onClick(()=>this.toggleTeams(!this.showTeams))
      MenuItem({ content: '显示现场头像' }).selected(this.showPeople).selectIcon(true)
        .onClick(()=>this.togglePeople(!this.showPeople))
      MenuItem({ content: '显示弹幕' }).selected(this.showComments).selectIcon(true)
        .onClick(()=>{this.showComments=!this.showComments})
      MenuItem({ content: '地图图层' }).onClick(()=>{this.layers=true})
    }
  }
  @Builder
  private fieldHeader(p:Place) {
    Row() {
      Glass({name:'close',label:'退出现场',action:()=>this.leave('back','')}).id('home.exitLive')
      Blank()
      Column({space:1}) {
        Text(p.name).fontWeight(FontWeight.Bold).fontSize(17).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
        Text(this.sharing || (this.room && this.showPeople ?
          this.dots.length ? this.dots.length+' 人共享位置' : '暂无位置共享' : '地点详情'))
          .fontColor('#68686B').fontSize(12).maxLines(1)
      }.constraintSize({minHeight:44,maxWidth:'60%'}).justifyContent(FlexAlign.Center)
        .borderRadius(24).backgroundBlurStyle(BlurStyle.COMPONENT_THIN).backgroundColor('#BBFFFFFF')
        .padding({left:14,right:14}).onClick(()=>this.leave('place',this.placeId)).id('home.livePlace')
      Blank()
      Stack() {
        if (this.sharing) {Glyph({name:'location',filled:true})}
        else {SymbolIcon({symbol:'more',side:22,tint:ink,pen:3})}
      }.width(46).height(46).accessibilityText('更多现场操作').backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
        .backgroundColor('#BBFFFFFF').borderRadius(23).bindMenu(this.liveMenu)
          .bindSheet($$this.sharePanel,this.shareSheet(),{detents:[374,SheetSize.LARGE],showClose:false})
    }.width('100%').padding({left:14,right:14}).hitTestBehavior(HitTestMode.Transparent)
  }
  @Builder
  private fieldTools() {
    Column({space:12}) {
      Column() {
        Stack() { Glyph({name:'layers'}) }.width(46).height(46).accessibilityText('地图图层')
          .onClick(()=>{this.layers=true}).id('live.layers')
          .bindSheet($$this.layers,this.layerSheet(),{detents:[528,SheetSize.LARGE],showClose:false})
        Divider().width(30).color('#22000000')
        Stack() {
          if (this.locating) {LoadingProgress().width(21).height(21)}
          else {Glyph({name:'location'})}
        }.width(46).height(46).enabled(!this.locating).accessibilityText('定位到我')
          .onClick(()=>this.locate()).id('live.locate')
          .bindSheet($$this.locationError,this.locationSheet(),{detents:[254,SheetSize.LARGE],showClose:false})
      }.backgroundBlurStyle(BlurStyle.COMPONENT_THIN).backgroundColor('#BBFFFFFF').borderRadius(24)
        .border({width:.6,color:'#21000000'})
      Stack() {FieldIcon({symbol:this.showRoutes?'hide':'route',color:'#FFFFFF'})}
        .width(46).height(46).borderRadius(23).backgroundColor('#04572B').border({width:1,color:'#FFFFFF'})
        .shadow({radius:3,color:'#29000000',offsetY:2}).onClick(()=>this.toggleTracks(!this.showRoutes))
        .accessibilityText(this.showRoutes?'隐藏线路':'显示线路').id('live.toggleRoutes')
      if (this.myFix) {
        Stack() {FieldIcon({symbol:'scope'})}.width(46).height(46).borderRadius(23)
          .backgroundBlurStyle(BlurStyle.COMPONENT_THIN).backgroundColor('#BBFFFFFF')
          .onClick(()=>this.recenter()).accessibilityText(this.showRoutes?'回到线路':'回到地点').id('live.recenter')
      }
    }.alignItems(HorizontalAlign.End).padding({right:14}).hitTestBehavior(HitTestMode.Transparent)
  }
  @Builder
  private routeList(p:Place) {
    Column() {
      Row({space:8}) {
        Text(p.name).fontSize(22).fontWeight(FontWeight.Bold).maxLines(1).flexShrink(1)
        Stack(){Glyph({name:'heart',filled:this.marked})}.width(44).height(44)
          .accessibilityText(this.marked?'取消收藏':'收藏地点').onClick(()=>{
            try {this.marked=togglePlace(p)} catch (_) {say('更新失败')}
          })
        Blank()
        Glass({name:'close',label:'关闭',action:()=>{this.showList=false}})
      }.width('100%').padding({bottom:8})
      List() {
        ListItem() {
          Row({space:10}) {
            FieldIcon({symbol:'map'})
            Text('全部线路').fontColor(ink).fontSize(17)
            Text(this.routes.length+' 条线路').fontColor(secondary).fontSize(15)
            Blank()
            if (!this.selectedVersion) {SymbolIcon({symbol:'done',tint:ink})}
          }.height(52).width('100%').onClick(()=>{this.choosePage(0);this.showList=false}).id('live.list.overview')
        }
        ForEach(this.routes,(route:Trail,i:number)=>{
          ListItem() {
            Row({space:6}) {
              if (route.version_id===this.selectedVersion) {SymbolIcon({symbol:'done',side:18,tint:ink})}
              Column() {
                RouteRow({trail:route,index:i,navigate:(target:string,id:string)=>{
                  this.showList=false
                  if (target==='route') this.choosePage(i+1)
                  else this.leave(target,id)
                }})
              }.layoutWeight(1)
            }.width('100%').id('live.list.route.'+i)
          }
        },(route:Trail)=>route.version_id)
      }.layoutWeight(1).divider({strokeWidth:0.5,color:'#26000000'}).width('100%')
    }.height('100%').width('100%').padding({left:16,right:16,top:12,bottom:16})
  }
  @Builder
  private layerChoice(mode:string,label:string) {
    Column({space:6}) {
      Stack({alignContent:Alignment.BottomEnd}) {
        Stack() {
          if (mode==='standard') {FieldIcon({symbol:'map',side:28})}
          else if (mode==='hybrid') {Glyph({name:'layers',diameter:27})}
          else {Glyph({name:'location',diameter:26})}
        }.width('100%').height(56)
        Text(label).fontSize(11).fontWeight(FontWeight.Medium).margin(4)
      }.width('100%').height(56).borderRadius(10).backgroundColor(mode==='standard'?'#DDF2D6':'#F1F1F5')
        .border({width:this.chosenLayer()===mode?2.5:.6,color:this.chosenLayer()===mode?'#00634D':'#18000000'})
      Stack() {
        if (this.chosenLayer()===mode) {SymbolIcon({symbol:'done',side:13,tint:'#FFFFFF',pen:3})}
      }.width(18).height(18).borderRadius(9).border({width:1,color:this.chosenLayer()===mode?ink:secondary})
        .backgroundColor(this.chosenLayer()===mode?ink:Color.Transparent)
    }.layoutWeight(1).accessibilityText(label+(this.chosenLayer()===mode?'，已选中':'')).id('live.layer.'+label)
      .onClick(()=>{this.hybrid=mode==='hybrid';this.satellite=mode!=='standard'})
  }
  private chosenLayer():string {
    return this.hybrid && this.mapProvider==='amap'?'hybrid':this.satellite?'satellite':'standard'
  }
  @Builder
  private switchRow(name:string,value:boolean,symbol:string,change:(value:boolean)=>void) {
    Row({space:10}) {
      SymbolIcon({symbol:symbol,side:21})
      Text(name).fontSize(16).layoutWeight(1)
      Toggle({type:ToggleType.Switch,isOn:value}).selectedColor('#00643D').onChange(change).accessibilityText(name)
    }.height(44).width('100%')
  }
  @Builder
  private layerSheet() {
    Scroll() {
      Column({space:12}) {
        Row() {
          Glass({name:'close',label:'关闭',diameter:40,action:()=>{this.layers=false}})
          Text('地图图层').fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1).textAlign(TextAlign.Center)
          Row().width(40)
        }.width('100%')
        Row({space:14}) {
          this.layerChoice('standard','标准')
          this.layerChoice('satellite','卫星')
          if (this.mapProvider==='amap') {this.layerChoice('hybrid','混合')}
        }.width('100%')
        Column() {
          this.switchRow('显示线路',this.showRoutes,'route',(v:boolean)=>this.toggleTracks(v))
          if (this.room) {
            Divider().color('#18000000')
            this.switchRow('现场头像',this.showPeople,'invite',(v:boolean)=>this.togglePeople(v))
            Divider().color('#18000000')
            this.switchRow('显示弹幕',this.showComments,'chat',(v:boolean)=>{this.showComments=v})
          }
          Divider().color('#18000000')
          this.switchRow('显示附近队伍',this.showTeams,'person',(v:boolean)=>this.toggleTeams(v))
        }.padding({left:16,right:16,top:4,bottom:4}).backgroundColor('#09A0A0A8').borderRadius(18)
        Row() {
          Text('地图来源').layoutWeight(1).fontSize(16)
          Button((this.mapProvider==='amap'?'高德地图':'原生地图')+'  ﹀').fontColor(ink).fontSize(15)
            .backgroundColor('#0D00634D').height(34).id('live.map.provider')
            .bindMenu([{value:'原生地图',action:()=>chooseMap(this.getUIContext(),false)},
              {value:'高德地图',action:()=>chooseMap(this.getUIContext(),true)}])
        }.width('100%')
        Button('完成').width('100%').height(46).fontSize(17).fontWeight(FontWeight.Bold)
          .backgroundColor('#00643D').onClick(()=>{this.layers=false})
      }.width('100%').padding({left:20,right:20,top:8,bottom:24})
    }.height('100%').width('100%').align(Alignment.Top)
  }
  @Builder
  private shareSheet() {
    Column({space:10}) {
      Row() {
        Text('取消').fontColor(ink).padding(8).onClick(()=>{this.sharePanel=false})
        Text('共享我的位置').textAlign(TextAlign.Center).fontSize(17).fontWeight(FontWeight.Bold).layoutWeight(1)
        Text('完成').fontColor(ink).padding(8).onClick(()=>{
          this.sharePanel=false
          if (this.minutes) this.ask(true,this.minutes)
        })
      }.width('100%')
      ForEach([0,15,30,60],(n:number)=>{
        Row() {
          Text(n?'共享精确位置 · '+n+' 分钟':'不共享').fontSize(16).layoutWeight(1)
          if (this.minutes===n) {SymbolIcon({symbol:'done',side:20,tint:ink})}
        }.height(44).width('100%').onClick(()=>{this.minutes=n})
      })
      Text('仅在地点范围内共享精确位置，场外成员也可见。离开现场地图或进入后台会停止共享。')
        .fontColor(secondary).fontSize(14).lineHeight(21)
    }.padding(18).width('100%')
  }
  @Builder
  private locationSheet() {
    Column({space:12}) {
      Text(this.denied?'定位未开启':'暂时无法定位').fontWeight(FontWeight.Bold).fontSize(22)
      Text('仍可浏览线路和聊天').fontSize(16).fontColor(secondary)
      Button(this.denied?'打开设置':'重新定位').height(46).width('100%').backgroundColor('#00643D').onClick(()=>{
        this.locationError=false
        if (this.denied) {
          const context=getContext(this) as common.UIAbilityContext
          context.startAbility({bundleName:'com.huawei.hmos.settings',abilityName:'com.huawei.hmos.settings.MainAbility',
            uri:'application_info_entry',parameters:{pushParams:context.abilityInfo.bundleName}}).catch(()=>say('请在设置中开启定位权限'))
        } else this.locate()
      })
      Button('继续浏览').height(46).width('100%').backgroundColor('#1100643D').fontColor(ink)
        .onClick(()=>{this.locationError=false})
    }.padding(18).width('100%')
  }
  @Builder
  private fieldChat() {
    if (this.room && this.editing) {
      Column() {
        MapComposer({room:this.room,compact:true,dismissRequest:this.dismissRequest,comments:this.showComments,unread:this.unread,
          toggle:()=>{this.showComments=!this.showComments},open:()=>this.chat(),close:()=>{this.editing=false},
          sent:()=>{this.editing=false;this.livePage()},picking:(v:boolean)=>{this.picking=v}})
      }.width('100%').padding({left:12,right:12,top:8,bottom:8}).backgroundColor('#EAFFFFFF')
    } else if (this.room) {
      Row({space:10}) {
        Text('发到'+this.room.title+'…').maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis}).fontColor('#74747A').fontSize(17).height(46).layoutWeight(1).padding({left:16})
          .borderRadius(24).backgroundColor('#F4FFFFFF').onClick(()=>{this.editing=true}).id('live.compose')
        Button('弹',{type:ButtonType.Circle}).fontWeight(FontWeight.Bold).fontSize(20).width(46).height(46)
          .backgroundColor(this.showComments?'#D6B4EDD1':'#DBFFFFFF').fontColor(this.showComments?'#045E2E':'#777777')
          .accessibilityText(this.showComments?'隐藏弹幕':'显示弹幕').id('chat.toggleComments')
          .onClick(()=>{this.showComments=!this.showComments})
        Stack({alignContent:Alignment.TopEnd}) {
          Stack(){SymbolIcon({symbol:'chat',side:22})}.width(46).height(46).borderRadius(24)
            .backgroundBlurStyle(BlurStyle.COMPONENT_THIN).backgroundColor('#BDFFFFFF')
            .onClick(()=>this.chat()).id('chat.toggleMap').accessibilityText('打开群聊')
          if (this.unread>0) {
            Text(this.unread>99?'99+':String(this.unread)).height(20).constraintSize({minWidth:20})
              .padding({left:4,right:4}).textAlign(TextAlign.Center).fontSize(11).fontColor('#FFFFFF')
              .backgroundColor('#FF3B30').borderRadius(10).offset({x:4,y:-4}).hitTestBehavior(HitTestMode.None)
          }
        }
      }.width('100%').padding({left:16,right:16})
    } else if (!api.token || api.guest) {
      Button('登录后参与现场聊天').height(46).backgroundColor('#EAFFFFFF').fontColor(ink).onClick(()=>this.chat())
    } else if (this.delayed) {
      Button('连接中断 · 重试').height(46).backgroundColor('#EAFFFFFF').fontColor(ink).onClick(()=>this.livePage())
    } else if (this.place?.room_id) {
      Row({space:6}) {
        LoadingProgress().width(18).height(18)
        Text('连接现场…').fontSize(14).fontColor(ink)
      }.padding(10).borderRadius(22).backgroundColor('#DEFFFFFF')
    }
  }
  @Builder
  private fieldBottom(p:Place) {
    Column({space:8}) {
      if (!this.editing && !this.selecting) {
        Stack({alignContent:Alignment.TopEnd}) {
          Stack() {
            FieldIcon({symbol:'walk',side:26,color:session.hike?'#FFFFFF':'#054024'})
          }.width(52).height(52).borderRadius(26).backgroundColor(session.hike?'#00643D':'#91FF6D')
            .border({width:1,color:'#D9FFFFFF'}).shadow({radius:4,color:'#30000000',offsetY:2}).onClick(()=>this.record())
            .accessibilityText(session.hike?'返回徒步记录':this.selectedVersion && this.showRoutes?'使用当前线路记录徒步':'自由记录徒步')
            .id('live.recordHike')
          if (session.hike) {
            Row().width(12).height(12).backgroundColor(session.active?'#FF3B30':'#FF9500').borderRadius(6)
              .border({width:2,color:'#FFFFFF'}).hitTestBehavior(HitTestMode.None)
          }
        }.alignSelf(ItemAlign.End).margin({right:11,bottom:8})
      }
      if (this.showRoutes && !this.editing) {
        if (this.note) {
          Button('线路未全部加载，轻点重试').backgroundColor('#EEFFFFFF').fontColor(ink).onClick(()=>this.routePage())
        }
        if (this.loadingRoutes && !this.routes.length) {
          LoadingProgress().width(32).height(32)
        } else {
          LiveCards({place:p,routes:this.routes,current:this.currentPage(),select:(index:number)=>this.choosePage(index),
            open:(t:Trail)=>this.leave('route',t.id),expand:()=>{this.showList=true}})
            .transition(TransitionEffect.translate({y:78}).combine(TransitionEffect.OPACITY))
        }
      }
      this.fieldChat()
    }.width('100%').padding({bottom:this.editing?0:32}).hitTestBehavior(HitTestMode.Transparent)
          .bindSheet($$this.showList,this.routeList(p),{detents:[SheetSize.MEDIUM,SheetSize.LARGE],showClose:false})
  }
  @Builder
  private field(p: Place) {
    Stack({alignContent:Alignment.TopStart}) {
      TrailMap({frame:this.camera,satellite:this.satellite,hybrid:this.hybrid,rotatable:this.mapProvider==='amap',
        creditInset:this.selecting?380:this.editing?180:this.showRoutes?232:100,
        firstActive:this.showRoutes?this.tracks.firstActive:-2,strokes:(this.showRoutes?this.tracks.lines:[]).concat(this.activity.reference).concat(this.activity.track),
        pins:this.mapPins(),livePerson:this.activePerson(),liveLook:this.activeLook(),lineTapped:(i:number)=>{
          const page=this.routes.findIndex((r:Trail)=>r.version_id===this.tracks.versions[i])
          if (page>=0 && this.showRoutes) this.choosePage(page+1)
        },moved:(frame:Frame)=>{this.following=false;this.manual=true;this.camera=frame;clearTimeout(this.nearJob);this.nearJob=setTimeout(()=>this.teamsNear(),300)},
        select:(key:string)=>{
          if (key.startsWith('mark:')) this.markerID=key.slice(5)
          else if (key.startsWith('nearby:')) this.openCell(key)
          else if (key.startsWith('user:')) this.selectMember(key)
          else if (key==='mountain'||key.startsWith('sight:')) this.leave('place',this.placeId)
        }}).id('live.map')
          .bindSheet($$this.showCell,this.nearbyMenu(),{detents:[SheetSize.MEDIUM,SheetSize.LARGE],showClose:false})
      Column({space:16}) {
        this.fieldHeader(p)
        Row() {
          Column({space:10}) {
            if (this.retryTrack && this.showRoutes) {
              Button('当前为简图，重试').fontColor(ink).backgroundColor('#ECFFFFFF').fontSize(13).height(36)
                .onClick(()=>this.detail()).id('live.retryTrack')
            }
            if (this.showComments && this.lines.length && this.fieldHeight>320) {
              LiveMessages({lines:this.lines,maxWidthVp:Math.min(420,this.fieldWidth*.76,this.fieldWidth-78),
                heightLimit:Math.min(184,Math.max(72,this.fieldHeight-308)),open:()=>this.chat(),
                inspect:(person:Person)=>this.viewAuthor(person)})
            }
          }.alignItems(HorizontalAlign.Start).margin({left:14}).hitTestBehavior(HitTestMode.Transparent)
          Blank().hitTestBehavior(HitTestMode.None)
          this.fieldTools()
        }.width('100%').alignItems(VerticalAlign.Top).hitTestBehavior(HitTestMode.Transparent)
      }.padding({top:56}).width('100%').hitTestBehavior(HitTestMode.Transparent)
      Column({space:4}) {
        if (this.selecting) {
          Column(){this.roster()}.width('100%').padding({left:10,right:10,bottom:28})
        } else {this.fieldBottom(p)}
      }.width('100%').align(Alignment.Bottom).hitTestBehavior(HitTestMode.Transparent)
        .position({x:0,y:'100%'}).markAnchor({x:0,y:'100%'})
    }.width('100%').height('100%')
      .onAreaChange((_old:Area,size:Area)=>{
        const next=Number(size.height)
        if (this.editing && this.fieldWidth===Number(size.width)) {
          if (this.fieldHeight-next>100) this.keyboardOpen=true
          if (this.keyboardOpen && next-this.fieldHeight>100 && !this.picking) {
            this.keyboardOpen=false
            this.dismissRequest++
          }
        } else this.keyboardOpen=false
        this.fieldWidth=Number(size.width)
        this.fieldHeight=next
        if (!this.manual && this.fieldHeight>320) this.updateTracks(true)
      })
  }
  build() {
    Stack() {
      if (this.place) {
        if (this.live) { this.field(this.place) }
        else { this.details(this.place) }
      } else {
        Column() {
          Row() {
            Glass({ action: () => this.leave('back', '') })
            Blank()
          }.width('100%')
          Blank()
          if (this.note) { Text(this.note).fontColor(ink).onClick(() => this.load()) }
          else { LoadingProgress().width(32).height(32) }
          Blank()
        }.width('100%').height('100%').padding({ top: 60, left: 16, right: 16, bottom: 80 })
      }
    }.width('100%').height('100%')
  }
}
