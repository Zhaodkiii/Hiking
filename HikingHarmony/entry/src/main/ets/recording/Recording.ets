import { MapChannels } from './MapChannels'
import { abilityAccessCtrl, common } from '@kit.AbilityKit'
import { recentFrame } from '../explore/HomeBrowse'
import { segmentDistance } from '../explore/LiveTracks'
import { Condition, conditions, photograph, gallery, removeShots, renderImage } from './Media'
import { fileUri } from '@kit.CoreFileKit'
import { geoLocationManager } from '@kit.LocationKit'
import { retryPending } from './Cloud'
import { api } from '../core/Api'
import { MapInspector } from './MapInspector'
import { Frame, Place as Destination, Point as Place, Pin, Stroke, fit, segments } from '../explore/Models'
import { TrailMap } from '../explore/TrailMap'
import { referenceRoute } from '../explore/Offline'
import { Point, validMark, compactDistance, fixStatus, ReferenceProgress, routeDistance } from './Track'
import { Hike, Mark, Shot, locationPoint, requestLocation, session } from './Session'
import { Glyph, RoundControl, duration, lines } from './Shared'
import { History, historyBack } from './History'

const INK = '#161D14'
const LIME = '#91FF6D'
let returnHandler: (() => boolean) | undefined = undefined

export function recordingBack(): boolean {
  return returnHandler ? returnHandler() : false
}

@Component
export struct Recording {
  @Prop revision: number = 0
  @Prop historyId: string = ''
  @Prop routeId: string = ''
  navigate: (route: string, id: string) => void = () => {}
  @State private page: string = ''
  @State private kind: string = '徒步'
  @State private title: string = ''
  @State private reversed:boolean = false
  @State private progress?:ReferenceProgress = undefined
  @State private frame: Frame = new Frame()
  @State private strokes: Stroke[] = []
  @State private pins: Pin[] = []
  @StorageProp('hiking.map.provider') private mapProvider:string = 'native'
  @State private satellite: boolean = false
  @State private hybrid: boolean = false
  @State private channelEditing:boolean = false
  @State private channelInput:number = 0
  @State private channelDismiss:number = 0
  @State private inspector:string = ''
  @State private trackVisible:boolean = true
  @State private marksVisible:boolean = true
  @State private targetPin:Pin[] = []
  @State private referenceLines:Stroke[] = []
  @State private elapsedMs: number = 0
  @State private meters: number = 0
  @State private signal: string = '等待定位'
  @State private distance: string = '0.00'
  @State private up: string = '0'
  @State private descent: string = '0'
  @State private moving: string = '0:00'
  @State private draft: boolean = false
  @State private active: boolean = false
  @State private busy: boolean = false
  @State private initial: number = 0
  @State private panel: number = 240
  @State private detent:number = 1
  @State private looking:boolean = false
  @State private locatingIssue:string = ''
  @State private fix?:Point = undefined
  @State private routeOffset:string=''
  @StorageProp('hikingForeground') @Watch('focusChanged') foreground:boolean=true
  @State private holding:boolean = false
  @State private holdValue:number=0
  @State private finishHint:boolean = false
  private hintTimer:number = -1
  private requestID:number = 0
  private historyOrigin:string = ''
  private browseFrame?:Frame
  private detailsScroll:Scroller = new Scroller()
  private draggingContent:boolean = false
  @State private available: number = 800
  @State private hint: string = ''
  @State private gps: string = ''
  @State private warning: string = ''
  @State private atCheckpoint: boolean = false
  @State private markName: string = ''
  @State private note: string = ''
  @State private shots: Shot[] = []
  @State private selectedKinds: string[] = []
  @State private index: number = 0
  @State private preview: string = ''
  private originals: Map<number, Shot> = new Map()
  private removed: Shot[] = []
  @State private marks: Mark[] = []
  @State private detail: string = ''
  private marker?: Mark
  @State private follow: boolean = true
  private last?: Point
  private timer: number = -1
  private seen: number = -1
  private zoom: number = 16
  private owner: string = ''
  private mounted: boolean = false

  private focusChanged():void {
    if(!this.foreground) {
      this.holding=false
      this.finishHint=false
      clearTimeout(this.hintTimer)
    }
  }
  private handleBack = (): boolean => {
    if (this.channelEditing) {
      this.channelDismiss++
      return true
    }
    if (this.inspector) {
      this.inspect('')
      return true
    }
    if (this.preview) {
      this.preview = ''
      return true
    }
    if (this.page === 'history') return historyBack()
    if (this.page) {
      this.dismissComposer()
      return true
    }
    if (this.detent === 2 || (this.active && this.detent===1)) {
      this.snap(this.active ? 0 : 1)
      return true
    }
    return false
  }

  aboutToAppear(): void {
    returnHandler = this.handleBack
    this.mounted = true
    this.owner = api.userId
    try {
      const context=this.getUIContext().getHostContext() as common.UIAbilityContext
      session.attach(context)
      if (!this.routeId && session.sync.since) {
        retryPending(context.cacheDir).catch((e: Error) => { this.warning = '待同步 · ' + e.message })
      }
      this.kind = session.hike?.activity ?? this.kind
      this.title = session.hike?.route ?? session.routeName
      this.reversed = session.reversed
      this.detent = session.active ? 0 : 1
      this.panel = this.detentHeight(this.detent)
      // A browsed camera is never a GPS observation and must not create a user pin.
      this.frame = recentFrame() ?? this.frame
      this.refresh()
      if (this.routeId === 'history' || this.routeId === 'cloud') {
        this.detail = this.historyId
        this.page = 'history'
      } else if (this.routeId) {
        this.loadRoute(this.routeId)
      } else if (this.strokes.length) {
        this.overview()
      } else if (!this.last) {
        this.locate(false)
      }
      this.timer = setInterval(() => this.refresh(), 750)
    } catch {
      this.warning = '本机记录暂时无法读取，请检查定位权限和存储空间'
    }
  }

  aboutToDisappear(): void {
    if (returnHandler === this.handleBack) returnHandler = undefined
    clearInterval(this.timer)
    clearTimeout(this.hintTimer)
    this.requestID++
    this.mounted = false
    this.cancelMark()
  }

  private async loadRoute(id: string): Promise<void> {
    this.busy = true
    try {
      const trail = await referenceRoute(id)
      const path: Point[] = []
      segments(trail).forEach((line: Place[], index: number) => {
        line.forEach((coord: Place) => {
          const p = new Point(coord.lat, coord.lon, 0)
          p.segment = index
          path.push(p)
        })
      })
      if (!this.mounted || this.owner !== api.userId) {
        return
      }
      if (path.length < 2) {
        throw new Error('无完整线路')
      }
      this.setReference(trail.title, path)
    } catch {
      this.warning = '无法加载完整参考线路，请检查网络或离线包'
    } finally {
      this.busy = false
    }
  }

  private setReference(title: string, path: Point[], reversed:boolean = false): void {
    try {
      session.replaceReference(title,path,reversed)
    } catch (error) {
      this.page = ''
      this.warning = (error as Error).message || '无法切换参考线路'
      return
    }
    this.historyOrigin=''
    this.reversed = reversed
    this.title = title
    this.page = ''
    this.seen = -1
    this.refresh()
    if (path.length) {
      this.overview()
    }
  }

  private overview(): void {
    if (this.strokes.length) {
      if(this.detent===2) this.snap(0)
      this.follow = false
      const bottom = this.detentHeight(this.detent)
      this.frame = fit(this.strokes, undefined, 280, Math.max(140,this.available-bottom-198)).shift(0,-bottom/2)
      this.browseFrame=this.frame
    }
  }

  private refresh(): void {
    if (this.owner !== api.userId) {
      session.pause()
      clearInterval(this.timer)
      this.navigate('back', '')
      return
    }
    const h = session.hike
    if(this.active && !session.active && h && this.detent===0) this.snap(1)
    this.active = session.active
    this.draft = h !== undefined
    this.elapsedMs = session.elapsed()
    this.moving = duration((h?.totals.moving ?? 0) * 1000)
    this.meters = h?.totals.meters ?? 0
    this.distance = (this.meters / 1000).toFixed(2)
    this.signal = fixStatus(this.active ? session.markerFix ?? this.last : this.last, Date.now())
    this.up = h && !h.totals.elevated ? '—' : (h?.totals.ascent ?? 0).toFixed(0)
    this.descent = (h?.totals.descent ?? 0).toFixed(0)
    const guide = session.guidance
    this.progress = this.active && Date.now() - guide.updatedAt <= 12000 ? guide.progress : undefined
    this.hint = this.progress ? (this.reversed ? '反向 · ' : '') + (this.progress.segmented ? '本段剩余 ' : '剩余 ') +
      routeDistance(this.progress.remaining) : (this.active && guide.updatedAt && Date.now() - guide.updatedAt > 12000 ?
      '等待定位' : guide.status || '')
    if (session.warning) {
      this.warning = session.warning
      session.warning = ''
    }
    if (this.seen !== session.points.length || (h?.marks.length ?? 0) !== this.marks.length) {
      this.seen = session.points.length
      this.referenceLines = lines(session.reference,'#714CE6')
      this.strokes = this.referenceLines.concat(lines(session.points))
      this.marks = h ? h.marks.slice() : []
      const tracked = session.last ?? session.points[session.points.length - 1]
      this.showPoint(this.last && this.last.time > (tracked?.time ?? 0) ? this.last : tracked)
    }
    if(this.active && session.markerFix && session.markerFix.time>(this.last?.time ?? 0)) {
      this.showPoint(session.markerFix)
    }
  }

  private showPoint(p?: Point): void {
    const pins = this.marks.map((m: Mark) => new Pin(m.id, m.title, new Place(m.point.lat, m.point.lon), '#D76326'))
    this.fix=p
    if(!p) this.gps=''
    if(this.inspector==='info') this.measureOffset()
    if (p) {
      this.last = p
      this.locatingIssue=''
      this.gps = p.lat.toFixed(5) + '°, ' + p.lon.toFixed(5) + '°\n水平精度 ±' + p.accuracy.toFixed(0) +
        ' 米\n定位于 ' + new Date(p.time).toLocaleString()
      pins.push(new Pin('me', '', new Place(p.lat, p.lon), '#0089FA'))
      if (this.follow && this.detent!==2) {
        this.frame = new Frame(p.lat, p.lon, this.zoom).shift(0, -this.detentHeight(this.detent) / 2)
      }
    }
    this.pins = pins
  }

  private layerFrame():Frame|undefined {
    const p=this.referenceLines[0]?.points[0] ?? this.fix
    if(p) return new Frame(p.lat,p.lon,this.satellite?8:13)
    // Reuse the visible map in the absence of a fix. Do not infer a user location.
    return this.frame.zoom>4?this.frame:undefined
  }
  private async locate(prompt:boolean):Promise<void> {
    if(this.looking || !this.mounted || this.owner!==api.userId) return
    const request=++this.requestID
    const context=this.getUIContext().getHostContext() as common.UIAbilityContext
    try {
      this.looking=true
      this.locatingIssue=''
      if(prompt) {
        await requestLocation(context)
      } else {
        const manager=abilityAccessCtrl.createAtManager()
        const token=context.applicationInfo.accessTokenId
        if(manager.checkAccessTokenSync(token,'ohos.permission.LOCATION')!==0 ||
          manager.checkAccessTokenSync(token,'ohos.permission.APPROXIMATELY_LOCATION')!==0 ||
          !geoLocationManager.isLocationEnabled()) return
      }
      if(request!==this.requestID || this.owner!==api.userId || !this.mounted) return
      if(prompt) this.follow=true
      const p=locationPoint(await geoLocationManager.getCurrentLocation())
      if(request!==this.requestID || this.owner!==api.userId || !this.mounted) return
      if(!(Math.abs(p.lat)<=90 && Math.abs(p.lon)<=180 && p.accuracy>=0 && p.time>0)) throw new Error('无有效定位')
      if(!this.last || p.time>=this.last.time) this.showPoint(p)
      else if(prompt) this.showPoint(this.last)
      if(prompt) this.targetPin=[]
    } catch {
      if(prompt && request===this.requestID) {
        this.locatingIssue='无法定位，请检查系统定位服务与应用权限'
        if(this.inspector!=='info') this.warning=this.locatingIssue
      }
    } finally {
      if(request===this.requestID) this.looking=false
    }
  }

  private detentHeight(value:number):number {
    if(value===0) return Math.max(76,Math.min(104,Math.round((this.available-80)*0.12)))
    if(value===2) return Math.max(224,this.available-72)
    return Math.max(224,Math.min(310,Math.round(this.available*0.30)))
  }
  private snap(value:number):void {
    this.detent=value
    this.getUIContext().animateTo({duration:300,curve:Curve.EaseOut},()=>{
      this.panel=this.detentHeight(value)
    })
    if(value!==2 && this.follow && this.last) this.showPoint(this.last)
  }
  private settle(velocity:number):void {
    if(this.draggingContent) return
    const projected=this.panel-Math.max(-1400,Math.min(1400,velocity))*0.15
    const lower=(this.detentHeight(0)+this.detentHeight(1))/2
    const upper=this.detentHeight(1)+Math.min(140,(this.detentHeight(2)-this.detentHeight(1))/2)
    let next=projected<lower?0:projected>upper?2:1
    if(Math.abs(velocity)>650 && next===this.detent) {
      next=Math.max(0,Math.min(2,this.detent+(velocity<0?1:-1)))
    }
    this.snap(next)
  }
  private openHistory():void {
    this.historyOrigin=this.page
    this.page='history'
  }

  private async start(): Promise<void> {
    if (this.busy) {
      return
    }
    this.busy = true
    this.warning = ''
    this.follow = true
    try {
      await session.start(this.kind, this.title)
      if (session.active) {
        this.snap(0)
      }
    } catch (err) {
      this.warning = (err as Error).message || '无法开始录制，请检查定位权限'
    } finally {
      this.busy = false
      this.refresh()
    }
  }

  private pause(): void {
    session.pause()
    this.refresh()
    if(this.detent!==1) this.snap(1)
  }

  private finish(): void {
    try {
      const h = session.finish(this.atCheckpoint)
      this.detail = h.id
      this.title = ''
      this.last = undefined
      this.historyOrigin=''
      this.seen = -1
      this.refresh()
      this.page = 'history'
    } catch (e) {
      this.warning = (e as Error).message
    }
  }

  private discard(): void {
    this.getUIContext().showAlertDialog({
      title: '放弃本次记录及其沿途标记和照片？',
      message: '此操作无法撤销。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '放弃记录', fontColor: '#C62F27', action: () => {
        try {
          if (session.hike) {
            session.remove(session.hike)
          }
          this.last = undefined
          this.seen = -1
          this.title = ''
          this.page = ''
          this.refresh()
          this.snap(1)
        } catch {
          this.warning = '未能清除草稿，请重试'
        }
      } }
    })
  }

  private async compose(takePhoto: boolean): Promise<void> {
    const fix = session.markerFix
    if (!session.hike || !fix || !validMark(fix, Date.now())) {
      this.warning = '尚未收到有效的定位点，请移至开阔处'
      return
    }
    const mark = new Mark(fix, session.hike.totals.meters)
    this.marker = mark
    this.markName = ''
    this.note = ''
    this.shots = []
    this.selectedKinds = []
    this.removed = []
    this.originals.clear()
    this.warning = ''
    this.index = 0
    this.page = 'compose'
    if (takePhoto) await this.capture(false)
  }

  private async capture(album: boolean): Promise<void> {
    const m = this.marker
    if (!m || this.shots.length >= 9 || this.busy) return
    this.busy = true
    try {
      const taken = album ? await gallery(9 - this.shots.length) : await photograph(this.getUIContext().getHostContext() as common.UIAbilityContext)
      if (this.marker !== m || !this.mounted || this.owner !== api.userId) {
        removeShots(taken)
        return
      }
      if (taken.length > 0) {
        this.index = this.shots.length
        this.shots = this.shots.concat(taken)
      }
    } catch {
      this.warning = '照片未保存，请重新拍摄或从相册选择'
    } finally {
      this.busy = false
    }
  }

  private async editShot(angle: number, square: boolean): Promise<void> {
    if (this.busy || this.index >= this.shots.length) return
    const index = this.index
    const old = this.shots[index]
    this.busy = true
    const next = new Shot(session.newAlbumPath())
    next.time = old.time
    next.segment = old.segment
    next.offset = old.offset
    try {
      await renderImage(old.path, next.path, angle, square)
      if (!this.mounted || !this.marker || this.shots[index] !== old) {
        removeShots([next])
        return
      }
      if (!this.originals.has(index)) this.originals.set(index, old)
      this.removed.push(old)
      this.shots[index] = next
    } catch {
      removeShots([next])
      this.warning = '未能编辑，已保留原照片'
    } finally {
      this.busy = false
    }
  }

  private undo(): void {
    const original = this.originals.get(this.index)
    if (!original || this.busy) return
    this.removed.push(this.shots[this.index])
    this.shots[this.index] = original
    this.originals.delete(this.index)
  }

  private removeCurrent(): void {
    if (this.busy || !this.shots.length) return
    this.removed.push(this.shots[this.index])
    this.shots.splice(this.index, 1)
    this.originals.delete(this.index)
    for (let i = this.index + 1; i <= this.shots.length; ++i) {
      const old = this.originals.get(i)
      if (old) {
        this.originals.set(i - 1, old)
        this.originals.delete(i)
      }
    }
    this.index = Math.max(0, this.index - 1)
  }

  private dismissComposer(): void {
    if (this.busy) return
    if (this.marker && (this.shots.length || this.note || this.markName || this.selectedKinds.length)) {
      this.getUIContext().showAlertDialog({
        title: '放弃本次编辑？', message: '未保存的标记和照片会被清除。',
        primaryButton: { value: '继续编辑', action: () => {} },
        secondaryButton: { value: '放弃', action: () => {
          this.cancelMark()
          this.page = ''
        } }
      })
    } else {
      this.cancelMark()
      this.page = ''
    }
  }

  private cancelMark(): void {
    if (!this.marker) return
    this.marker = undefined
    try {
      removeShots(this.removed.concat(this.shots))
    } catch {
      this.warning = '临时照片清理失败'
    }
    this.shots = []
    this.removed = []
    this.originals.clear()
  }

  private saveMark(): void {
    const m = this.marker
    const h = session.hike
    if (!m || !h || h.owner !== api.userId || this.busy) {
      return
    }
    const kinds = conditions.filter((c: Condition) => this.selectedKinds.includes(c.symbol))
    m.title = this.markName.trim() || kinds.map((c: Condition) => c.name).join(' · ') || '沿途照片'
    m.category = kinds.length ? kinds[0].symbol : 'camera.fill'
    m.shots = this.shots.slice()
    if (!this.markName.trim() && !kinds.length && !m.shots.length) {
      this.warning = '请输入标记名称或选择路况'
      return
    }
    m.note = this.note.trim()
    h.marks.push(m)
    try {
      session.save(h)
      this.marker = undefined
      try {
        removeShots(this.removed.filter((r: Shot) => !m.shots.some((s: Shot) => s.path === r.path)))
      } catch {
        this.warning = '标记已保存，临时照片清理失败'
      }
      this.shots = []
      this.removed = []
      this.originals.clear()
      this.page = ''
      this.refresh()
    } catch {
      h.marks.pop()
      this.warning = '标记未保存，请检查存储空间'
    }
  }

  @Builder
  private metric(value: () => string, label: string) {
    Column({ space: 3 }) {
      Text(value()).fontSize(22).fontWeight(FontWeight.Medium).maxLines(1).minFontSize(15).maxFontSize(22).fontColor(INK)
      Text(label).fontSize(11).fontColor('#84161D14')
    }.layoutWeight(1)
  }

  @Builder
  private row(icon: string, title: string, value: string, action: () => void) {
    Row({ space: 12 }) {
      Glyph({ type: icon, side: 18 })
      Text(title).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
      Blank()
      Text(icon === 'walk' && title === '活动类型' ? this.kind : icon === 'map' && title === '参考线路' ? this.title || '选择' : value).fontSize(14).fontColor('#82161D14').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '45%' })
      Glyph({ type: 'more', side: 15 })
    }.height(46).width('100%').padding({ left: 21, right: 17 }).onClick(action)
  }

  @Builder
  private startButton(compact:boolean) {
    Button('开始').fontColor(INK).backgroundColor(LIME).fontWeight(FontWeight.Bold)
      .width(compact ? 82 : '100%').height(45).enabled(!this.busy).id('recording.start').onClick(() => this.start())
  }

  @Builder
  private actionsMenu() {
    Menu() {
      if(this.active) {
        MenuItem({content:'拍摄沿途照片'}).onClick(()=>this.compose(true))
        MenuItem({content:'标记地点与路况'}).onClick(()=>this.compose(false))
      }
      MenuItem({content:'消息'}).onClick(()=>this.navigate('social',''))
      MenuItem({content:'沿途标记（'+this.marks.length+'）'}).onClick(()=>this.page='marks')
      MenuItem({content:this.title?'管理跟线':'选择参考线路'}).onClick(()=>this.page='routes')
      MenuItem({content:'GPS 详情'}).onClick(()=>this.page='info')
      MenuItem({content:'本地徒步记录'}).onClick(()=>this.openHistory())
      MenuItem({content:'收起记录页面'}).onClick(()=>this.navigate('back',''))
      if(!this.active) {
        MenuItem({content:'结束并保存记录'}).onClick(()=>{
          this.getUIContext().showAlertDialog({title:'结束本次记录？',message:'保存后将无法继续本次记录。',
            primaryButton:{value:'保持暂停',action:()=>{}},
            secondaryButton:{value:'结束并保存',action:()=>{if(!this.active && this.draft) this.finish()}}})
        })
        MenuItem({content:'放弃本次记录'}).onClick(()=>this.discard())
      }
    }
  }

  @Builder
  private endControl() {
    Stack() {
      Button({type:ButtonType.Circle}) {
        Glyph({type:'stop',color:'#FFFFFF',side:24})
      }.width(60).height(60).backgroundColor('#FF3B30').id('recording.finish')
        .accessibilityText('结束并保存记录').accessibilityDescription('长按结束记录')
        .onTouch((e:TouchEvent)=>{
          if(e.type===TouchType.Down) {
            this.finishHint=false
            this.holdValue=0
            this.holding=true
            this.getUIContext().animateTo({duration:1200,curve:Curve.Linear},()=>{this.holdValue=100})
          } else if(e.type===TouchType.Up || e.type===TouchType.Cancel) this.holding=false
        })
        .gesture(LongPressGesture({duration:1200,repeat:false}).onAction(()=>{
          if(!this.holding || !this.foreground || this.active || !this.mounted || !this.draft || this.busy || this.page) return
          this.holding=false
          this.finish()
        }).onActionCancel(()=>this.holding=false))
        .onClick(()=>{
          if(this.page || this.active || !this.draft) return
          this.finishHint=true
          clearTimeout(this.hintTimer)
          this.hintTimer=setTimeout(()=>this.finishHint=false,2000)
        })
      if(this.holding) {
        Progress({value:this.holdValue,total:100,type:ProgressType.Ring}).width(72).height(72).color('#FF3B30')
          .style({strokeWidth:4}).hitTestBehavior(HitTestMode.None)
      }
      if(this.finishHint) {
        Text('长按结束记录').fontSize(12).fontWeight(FontWeight.Bold).padding(7).borderRadius(18)
          .backgroundColor('#EFFFFFFF').translate({y:-50}).hitTestBehavior(HitTestMode.None)
      }
    }.width(72).height(72)
  }

  @Builder
  private controls() {
    if(!this.draft) {
      Row() { this.startButton(false) }
        .width('100%').padding({left:16,right:16,top:6,bottom:6}).backgroundColor('#8AFFFFFF')
    } else {
      Row() {
        Button({type:ButtonType.Circle}) { Glyph({type:'dots',side:23}) }
          .height(42).width(42).backgroundColor('#E9E9EB').bindMenu(this.actionsMenu).accessibilityText('更多操作')
        Row({space:24}) {
          if(this.active) {
            Button({type:ButtonType.Circle}) { Glyph({type:'pause',side:25,color:'#FFFFFF'}) }
              .width(60).height(60).backgroundColor('#FF9500').id('recording.pause')
              .accessibilityText('暂停记录').onClick(()=>this.pause())
          } else {
            Button({type:ButtonType.Circle}) { Glyph({type:'resume',side:24,color:'#FFFFFF'}) }
              .width(60).height(60).backgroundColor('#009433').enabled(!this.busy).id('recording.resume')
              .accessibilityText('继续记录').onClick(()=>this.start())
            this.endControl()
          }
        }.layoutWeight(1).height(76).justifyContent(FlexAlign.Center)
        Blank().width(42)
      }.width('100%').padding({left:16,right:16,bottom:3}).backgroundColor('#66FFFFFF')
    }
  }

  @Builder
  private compactMetric(value: () => string, unit: () => string, label: string) {
    Column({space:4}) {
      Text() {
        Span(value())
        if (unit()) { Span(' ' + unit()).fontSize(15) }
      }.fontWeight(FontWeight.Bold).maxLines(1).fontSize(21).minFontSize(12).maxFontSize(21).fontColor(INK)
      Text(label).fontSize(11).fontColor('#99161D14')
    }.layoutWeight(1)
  }

  @Builder
  private compactCard() {
    Row({space:8}) {
      Row({space:4}) {
        this.compactMetric(() => (this.elapsedMs < 600000 ? '0' : '') + duration(this.elapsedMs), () => '', '耗时')
        this.compactMetric(() => compactDistance(this.meters), () => this.meters < 1000 ? '米' : '公里', '里程')
        this.compactMetric(() => this.up, () => this.up === '—' ? '' : '米', '爬升')
      }.layoutWeight(1).constraintSize({minHeight:44}).id('recording.drawer')
        .accessibilityDescription('展开记录面板').onClick(() => this.snap(1))
      if (!this.draft) {
        this.startButton(true)
      }
    }.width('100%').layoutWeight(1).padding({left:16,right:16,bottom:12})
  }

  @Builder
  private drawer() {
    Column() {
      Row() {
        Row().width(this.panel<=145?44:52).height(4).borderRadius(8).backgroundColor('#4D161D14')
      }.height(16).width('100%').justifyContent(FlexAlign.Center)
        .accessibilityText(this.detent===2?'收起面板':'展开面板').onClick(()=>this.snap(this.detent===2?1:this.detent+1))
      if (this.panel <= 145) {
        this.compactCard()
      } else {
        Row() {
          this.metric(() => duration(this.elapsedMs), '耗时')
          this.metric(() => this.distance, '距离 · km')
          this.metric(() => this.up, '爬升 · m')
        }.height(60).padding({ left: 12, right: 12 }).width('100%')
          .onClick(() => this.snap(0))
        Scroll(this.detailsScroll) {
          Column() {
            if (!this.draft) {
              this.row('walk', '活动类型', this.kind, () => { this.page = 'kind' })
              this.row('map', '参考线路', this.title || '选择', () => { this.page = 'routes' })
            } else {
              if (!this.active) {
                Text('徒步已暂停').fontSize(16).fontWeight(FontWeight.Bold).padding(6)
                Text('继续将开启新轨迹段，暂停期间不计入运动时间。').fontSize(12).fontColor('#7A161D14')
                Row() {
                  Text('按上次记录时间结束').fontSize(13)
                  Blank()
                  Toggle({ type: ToggleType.Switch, isOn: this.atCheckpoint }).onChange((v: boolean) => {
                    this.atCheckpoint = v
                  })
                }.width('100%').padding({ left: 21, right: 18 })
              }
              Row() {
                this.metric(() => this.moving, '移动时间')
                this.metric(() => this.descent, '下降 · m')
                this.metric(() => ((Number(this.distance) * 3600000) / Math.max(this.elapsedMs, 1)).toFixed(1), '均速 · km/h')
              }.height(60).width('100%')
              this.row('mark', '沿途标记', this.marks.length.toString(), () => { this.page = 'marks' })
              this.row('map', '全程概览', this.title, () => this.overview())
            }
            if (this.panel > this.detentHeight(1)+20) {
              this.row('history', '本地徒步记录', '', () => this.openHistory())
              this.row('gps', 'GPS 详情', '', () => { this.page = 'info' })
              this.row('close','收起记录页面','',()=>this.navigate('back',''))
              if (this.draft && !this.active) {
                Button('放弃本次记录').fontColor('#C62F27').backgroundColor(Color.Transparent).onClick(() => this.discard())
              }
            }
          }.width('100%')
        }.layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        this.controls()
      }
    }.height(this.panel).width(this.panel<=145 && this.draft?'91%':'100%').borderRadius(this.panel<=145?46:36).clip(true)
      .backgroundColor('#AAF5FFEB').backdropBlur(34).border({ width: 0.5, color: '#230A1707' })
      .shadow({ radius: 14, color: '#1716270B' })
      .parallelGesture(PanGesture({ direction: PanDirection.Vertical, distance: 6 })
        .onActionStart((e:GestureEvent) => {
          this.initial=this.panel
          const inside=e.fingerList[0]?.localY ?? 0
          const offset=this.detent===0?0:(this.detailsScroll.currentOffset()?.yOffset ?? 0)
          this.draggingContent=inside>76 && (offset>1 || (this.detent===2 && e.offsetY<0))
        })
        .onActionUpdate((e:GestureEvent) => {
          if(this.draggingContent) return
          this.holding=false
          this.panel=Math.max(this.detentHeight(0),Math.min(this.detentHeight(2),this.initial-e.offsetY))
        })
        .onActionEnd((e:GestureEvent)=>this.settle(e.velocityY))
        .onActionCancel(()=>{if(this.mounted) this.snap(this.detent)}))
  }

  private inspect(name:string):void {
    this.getUIContext().animateTo({duration:210,curve:Curve.EaseOut},() => { this.inspector = name })
    if (name === 'info') {
      this.measureOffset()
      this.locate(false)
    }
  }

  private measureOffset():void {
    this.routeOffset=''
    const fix=this.fix
    if(!fix || !session.reference.length) return
    const scale=Math.PI*6371008.8/180
    const east=scale*Math.cos(fix.lat*Math.PI/180)
    let offset=Infinity
    for(let i=1;i<session.reference.length;i++) {
      const a=session.reference[i-1]
      const b=session.reference[i]
      if(a.segment!==b.segment) continue
      const x=((a.lon-fix.lon+540)%360-180)*east
      const dx=((b.lon-a.lon+540)%360-180)*east
      offset=Math.min(offset,segmentDistance(0,0,x,(a.lat-fix.lat)*scale,x+dx,(b.lat-fix.lat)*scale))
    }
    if(Number.isFinite(offset)) this.routeOffset=Math.round(offset)+' 米'
  }

  private mapPins():Pin[] {
    const visible = this.marksVisible ? this.pins : this.pins.filter((p:Pin) => p.id === 'me')
    return visible.concat(this.targetPin)
  }

  @Builder
  private layerTile() {
    Stack({alignContent:Alignment.BottomEnd}) {
      if(this.mapProvider==='native' && this.layerFrame()) {
        TrailMap({frame:this.layerFrame()!,interactive:false,satellite:this.satellite,externalCredit:true})
          .hitTestBehavior(HitTestMode.None)
      } else {
        Stack() {
          Glyph({ type: this.hybrid && this.mapProvider === 'amap' ? 'layers' : this.satellite ? 'globe' : 'map',side:22 })
        }.width('100%').height('100%').backgroundColor('#AAEDEFF1')
      }
      Text(this.hybrid && this.mapProvider==='amap' ? '混合' : this.satellite ? '卫星' : '标准')
        .fontSize(10).fontWeight(FontWeight.Bold).fontColor(INK).padding({left:4,right:4,top:1,bottom:1})
        .backgroundColor('#DEFFFFFF').borderRadius(8).margin(3)
    }.width(74).height(53).borderRadius(9).clip(true).border({width:1.8,color:'#FFFFFF'})
      .shadow({radius:4,color:'#30000000',offsetY:1})
      .onClick(()=>this.inspect('layers')).accessibilityText('地图图层').id('recording.layers')
  }
  @Builder
  private trackingMenu() {
    Menu() {
      MenuItem({content:'自由浏览'}).selected(!this.follow).selectIcon(true).onClick(()=>this.follow=false)
      MenuItem({content:'跟随位置'}).selected(this.follow && !!this.last).selectIcon(true).onClick(()=>this.locate(true))
    }
  }
  @Builder
  private recenter() {
    RoundControl({type:'gps',label:this.looking?'正在定位':'回到我的位置',
      tint:this.follow && this.fix?'#007BFF':INK,action:()=>this.locate(true),side:42})
      .id('recording.recenter').bindContextMenu(this.trackingMenu(),ResponseType.LongPress)
  }
  @Builder
  private mapTools() {
    Menu() {
      if(this.active && !this.quickTools()) {
        MenuItem({content:'拍摄沿途照片'}).onClick(()=>this.compose(true))
        MenuItem({content:'添加路况标记'}).onClick(()=>this.compose(false))
      }
      MenuItem({content:'地图图层'}).onClick(()=>this.inspect('layers'))
      MenuItem({content:'搜索地点'}).onClick(()=>this.inspect('search'))
      MenuItem({content:'位置详情'}).onClick(()=>this.inspect('info'))
    }
  }
  private quickTools():boolean {
    return this.active && !this.channelEditing && !this.inspector && this.available-this.panel>310
  }
  @Builder
  private recordingOverlay() {
    Column() {
      if(this.channelEditing || this.available-this.panel>152) {
        if (this.draft && !this.active) {
          Text('已暂停').fontSize(15).fontWeight(FontWeight.Bold).textAlign(TextAlign.Center)
            .width('100%').padding(6).backgroundColor('#FFD445')
        }
        Row() {
          RoundControl({ type: 'close', label: '收起记录页面', action: () => this.navigate('back', '') }).id('recording.close')
          Blank()
          if (this.draft) {
            Button({type:ButtonType.Circle}) {
              Glyph({type:this.signal === 'GPS' ? 'dots' : 'weak',side:23,color:this.signal === 'GPS' ? INK : '#FF9500'})
            }
              .width(44).height(44).backgroundColor('#77FFFFFF').backdropBlur(22)
              .bindMenu(this.mapTools)
              .accessibilityText('更多地图工具，' + this.signal).id('recording.tools')
          } else {
            this.layerTile()
          }
        }.width('100%').alignItems(VerticalAlign.Top).padding({left:5,right:5})
        if (this.warning || this.hint) {
          Text(this.warning || this.hint).fontSize(13).fontColor('#263527').borderRadius(20)
            .padding(11).backgroundColor('#EDFFFFFF').onClick(() => { this.warning = '' })
        }
      }
      Blank()
      if (!this.channelEditing && !this.inspector && this.available - this.panel > 235) {
        Row() {
          if (this.draft) {
            Column({space:8}) {
              RoundControl({type:'chat',label:'发消息',action:() => {
                if (api.guest || !api.token) this.navigate('login','')
                else this.channelInput++
              }}).id('recording.chat')
              if (this.quickTools()) {
                RoundControl({type:'camera',label:'拍摄沿途照片',action:() => this.compose(true)}).id('recording.quickCamera')
              }
            }
            Blank()
            Button() {
              Row({space:5}) {
                Glyph({type:'gps',side:15,color:'#00634D'})
                Text(this.title || '导航').fontWeight(FontWeight.Medium).fontSize(15).fontColor(INK)
                  .maxLines(1).constraintSize({maxWidth:95}).textOverflow({overflow:TextOverflow.Ellipsis})
                Glyph({type:'more',side:14})
              }.padding({left:13,right:12})
            }.backgroundColor('#88FFFFFF').backdropBlur(20).height(44).margin({right:9})
              .onClick(() => { this.page = 'routes' })
            Column({space:8}) {
              if (this.quickTools()) {
                RoundControl({type:'waypoint',label:'添加路况标记',action:() => this.compose(false)}).id('recording.quickMark')
              }
              this.recenter()
            }
          } else {
            this.recenter()
            Blank()
            Column({ space: 5 }) {
              RoundControl({ type: 'search', label: '搜索地点', action: () => this.inspect('search') }).id('recording.search')
              RoundControl({ type: 'info', label: '位置详情', action: () => this.inspect('info') })
            }
          }
        }.width('100%').alignItems(VerticalAlign.Bottom).padding({left:5,right:5}).margin({bottom:this.draft?(this.quickTools()?28:12):38})
      }
      if (!this.channelEditing && this.inspector!=='search') { this.drawer() }
    }.padding({top:60,left:8,right:8,bottom:this.draft && this.detent===0?24:12}).width('100%').height('100%')
      .hitTestBehavior(HitTestMode.Transparent)
    if (this.draft && api.token && !api.guest) {
      Column() {
        MapChannels({navigate:this.navigate, inputRequest:this.channelInput, dismissRequest:this.channelDismiss,
          onEditing:(value:boolean) => { this.channelEditing = value },
          space:this.channelEditing ? this.available - (this.active ? 142 : 174) :
            this.available - this.panel - (this.active ? 272 : 304),
          suspended:session.guidance.outside || !!this.warning || !!this.inspector})
      }.width('100%').padding({left:14,right:14,top:this.active ? 60 : 92}).height('100%')
        .visibility(this.channelEditing || (this.available-this.panel>180 && !this.inspector)?Visibility.Visible:Visibility.Hidden)
        .hitTestBehavior(HitTestMode.Transparent)
    }
    if (this.inspector) {
      Row().width('100%').height('100%').backgroundColor('#01000000').onClick(()=>this.inspect(''))
      Column() {
        MapInspector({panel:this.inspector,satellite:$satellite,hybrid:$hybrid,trackVisible:$trackVisible,marksVisible:$marksVisible,
          fix:this.fix,status:this.signal,locating:this.looking,issue:this.locatingIssue,routeOffset:this.routeOffset,
          available:this.available-88-(this.inspector==='search'?0:this.panel),hasTarget:this.targetPin.length>0,
          removeTarget:()=>{this.targetPin=[]},close:() => this.inspect(''),locate:() => this.locate(true),
          select:(p:Destination) => {
            if (p.center_lat === undefined || p.center_lon === undefined) return
            this.follow = false
            this.targetPin = [new Pin('searched',p.name,new Place(p.center_lat,p.center_lon),'#CA4933')]
            this.frame = new Frame(p.center_lat,p.center_lon,14).shift(0,-this.panel/2)
            this.browseFrame=this.frame
            this.inspect('')
          }})
      }.width('100%').constraintSize({maxWidth:434}).padding({left:12,right:12,top:60}).height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
    }
  }

  @Builder
  private sheet() {
    Stack({ alignContent: Alignment.Bottom }) {
      Row().width('100%').height('100%').backgroundColor('#33000000').onClick(() => {
        this.dismissComposer()
      })
      Column({ space: 10 }) {
        Row() {
          Blank()
          Text(this.page === 'kind' ? '活动类型' : this.page === 'routes' ? (this.title ? '管理跟线' : '参考线路') :
            this.page === 'marks' ? '沿途标记' : this.page === 'compose' ? '标记地点与路况' : 'GPS 详情')
            .fontWeight(FontWeight.Bold).fontSize(17)
          Blank()
        }.height(45)
        if (this.page === 'kind') {
          ForEach(['徒步', '步行'], (name: string) => {
            this.row('walk', name, this.kind === name ? '✓' : '', () => {
              this.kind = name
              this.page = ''
            })
          })
        } else if (this.page === 'routes') {
          if (this.title && session.reference.length > 1) {
            if (this.progress) {
              Row() {
                Text((this.progress.segmented ? '本段进度 ' : '线路进度 ') + routeDistance(this.progress.along)).fontSize(15)
                Blank()
                Text('剩余 ' + routeDistance(this.progress.remaining)).fontSize(15)
              }.width('100%').padding({left:20,right:20})
              Progress({value:this.progress.along,total:Math.max(0.001,this.progress.along + this.progress.remaining)})
                .color('#00634D').width('90%')
            } else {
              Text(this.reversed ? '反向跟线' : '按原方向跟线').fontSize(15).fontColor('#788177')
            }
            this.row('map','查看全线',this.title,() => { this.page = ''; this.overview() })
            this.row('resume',this.reversed ? '恢复原方向' : '反向跟线','',() => {
              this.setReference(this.title,session.reference.slice().reverse(),!this.reversed)
            })
            this.row('history','更换线路','',() => this.openHistory())
            Button('结束跟线').width('100%').height(44).fontColor('#D8302B').backgroundColor(Color.Transparent)
              .id('recording.route.stop').onClick(() => {
                this.getUIContext().showAlertDialog({title:'结束跟线？',message:this.draft ?
                  (this.active ? '仅移除参考线路，徒步记录将继续。' : '仅移除参考线路，本次记录将保持暂停。') : '仅移除参考线路。',
                  primaryButton:{value:'取消',action:() => {}},
                  secondaryButton:{value:'结束跟线',action:() => this.setReference('',[])}})
              })
          } else {
            this.row('history', '从路线或活动中选择', '', () => this.openHistory())
            this.row('search', '探索路线', '', () => this.navigate('home', ''))
          }
        } else if (this.page === 'info') {
          Text(this.gps || '尚未收到有效的定位点。').textAlign(TextAlign.Center).lineHeight(22).fontSize(14)
          this.row('gps', '重新定位', '', () => {
            this.page = ''
            this.locate(true)
          })
          this.row('history', '本地徒步记录', '', () => this.openHistory())
          this.row('chat', '消息', '', () => this.navigate('social', ''))
          this.row('mark', '沿途标记', this.marks.length.toString(), () => { this.page = 'marks' })
        } else if (this.page === 'compose') {
          Scroll() {
            Column({ space: 12 }) {
              Text('当前位置 · ' + this.distance + ' km').fontSize(13).fontColor('#768277')
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(conditions, (c: Condition) => {
                  Column({ space: 3 }) {
                    Text(c.glyph).fontSize(24)
                    Text(c.name).fontSize(11).fontColor(INK)
                  }.height(64).width('20%').justifyContent(FlexAlign.Center).borderRadius(14)
                    .backgroundColor(this.selectedKinds.includes(c.symbol) ? '#DEFFD5' : Color.Transparent)
                    .onClick(() => {
                      this.selectedKinds = this.selectedKinds.includes(c.symbol) ?
                        this.selectedKinds.filter((v: string) => v !== c.symbol) : this.selectedKinds.concat([c.symbol])
                    })
                }, (c: Condition) => c.symbol)
              }.width('100%')
              TextInput({ text: this.markName, placeholder: '地点名称（选填）' }).maxLength(160)
                .onChange((v: string) => { this.markName = v })
              TextArea({ text: this.note, placeholder: '补充路况或提醒（选填）' }).height(76).maxLength(4000)
                .onChange((v: string) => { this.note = v })
              if (this.shots.length) {
                List({space: 7}) {
                  ForEach(this.shots, (s: Shot, i: number) => {
                    ListItem() {
                      Image(fileUri.getUriFromPath(s.path)).height(76).width(76).borderRadius(13)
                        .border({width: this.index === i ? 3 : 0, color: '#22853B'})
                        .onClick(() => {
                          if (this.index === i) this.preview = fileUri.getUriFromPath(s.path)
                          this.index = i
                        })
                    }
                  }, (s: Shot, i: number) => s.path + i)
                }.listDirection(Axis.Horizontal).height(80).width('100%')
                Row({space: 18}) {
                  Text('旋转').onClick(() => this.editShot(90, false))
                  Text('方形裁剪').onClick(() => this.editShot(0, true))
                  Text('还原').onClick(() => this.undo())
                  Text('删除').fontColor('#CE3B2A').onClick(() => this.removeCurrent())
                }
              }
              if (this.shots.length < 9) {
                this.row('camera', '拍摄照片', this.shots.length + ' / 9', () => this.capture(false))
                this.row('add', '从相册选择', '', () => this.capture(true))
              }
            }.width('100%')
          }.constraintSize({maxHeight: Math.max(180, this.available - 300)}).scrollBar(BarState.Off)
          if (this.warning) {
            Text(this.warning).fontColor('#B22A24').fontSize(12)
          }
          Button('保存标记').width('100%').backgroundColor(LIME).fontColor(INK).enabled(!this.busy)
            .onClick(() => this.saveMark())
        } else if (this.page === 'marks') {
          if (!this.marks.length) {
            Text('暂无沿途标记').fontColor('#777777')
          }
          List() {
            ForEach(this.marks, (m: Mark) => {
              ListItem() {
                Row({ space: 12 }) {
                  if (m.shots.length) {
                    Image(fileUri.getUriFromPath(m.shots[0].path)).height(76).width(76).borderRadius(15)
                  }
                  Column({ space: 4 }) {
                    Text(m.title).fontWeight(FontWeight.Bold)
                    Text(m.note).fontSize(13)
                    Text((m.offset / 1000).toFixed(2) + ' km').fontSize(11).fontColor('#888888')
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                }.padding(10).width('100%').onClick(() => {
                  this.follow = false
                  if(this.detent===2) this.snap(0)
                  this.marksVisible=true
                  this.frame = new Frame(m.point.lat,m.point.lon,17).shift(0,-this.detentHeight(this.detent)/2)
                  this.browseFrame=this.frame
                  this.page = ''
                })
              }
            }, (m: Mark) => m.id)
          }.height(this.marks.length ? 300 : 0)
        }
        Button('关闭').width('100%').backgroundColor('#EFF1EF').fontColor(INK).onClick(() => {
          this.dismissComposer()
        })
      }.padding({ top: 15, left: 18, right: 18, bottom: 35 }).borderRadius({ topLeft: 34, topRight: 34 })
        .width('100%').backgroundColor('#FFFFFF')
    }.width('100%').height('100%').transition(TransitionEffect.move(TransitionEdge.BOTTOM))
  }

  private mapCreditInset():number {
    if (this.inspector==='search') return 20
    if (this.channelEditing) return 92
    if (this.available - this.panel <= 235) return this.panel + 22
    const controls = this.draft ? (this.quickTools() ? 165 : 91) : 108
    return this.panel + controls
  }
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.page === 'history') {
        History({ initial: this.detail, cloud: this.routeId === 'cloud', navigate: this.navigate,
          pick: (name: string, path: Point[]) => this.setReference(name, path),
          close: () => {
            if (this.routeId === 'history' || this.routeId === 'cloud') {
              this.navigate('back', '')
            } else {
              this.detail = ''
              this.page = this.historyOrigin
              this.historyOrigin = ''
              if(this.browseFrame && !this.follow) this.frame=this.browseFrame
            }
          }
        })
      } else {
        TrailMap({ frame: this.frame, creditInset: this.mapCreditInset(), pins: this.mapPins(),
          strokes: this.trackVisible ? this.strokes : this.referenceLines,
          satellite: this.satellite, hybrid:this.hybrid, rotatable:true,
          moved: (f: Frame) => {
            this.follow = false
            this.zoom = f.zoom
            this.browseFrame = f
          },
          select: (id: string) => {
            if (id === 'me') this.inspect('info')
            else if (id === 'searched') this.targetPin = []
            else this.page = 'marks'
          }
        })
        this.recordingOverlay()
        if (this.page) {
          this.sheet()
        }
        if (this.preview) {
          Image(this.preview).width('100%').height('100%').objectFit(ImageFit.Contain)
            .backgroundColor('#E6000000').onClick(() => { this.preview = '' })
        }
      }
    }.height('100%').width('100%').onAreaChange((_a: Area, b: Area) => {
      const height=Number(b.height)
      if(!Number.isFinite(height) || height<=0 || height===this.available) return
      this.available=height
      if(!this.channelEditing && !this.inspector && !this.page) this.panel=this.detentHeight(this.detent)
    })
  }
}
