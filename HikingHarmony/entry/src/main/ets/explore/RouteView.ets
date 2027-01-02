import { showRouteShare } from './RouteShare'
import { common } from '@kit.AbilityKit'
import { LineIcon } from '../core/LineIcon'
import { api } from '../core/Api'
import { pasteboard } from '@kit.BasicServicesKit'
import { Frame, Navigate, Page, Pin, Place, Sample, Stroke, Trail, Waypoint, Point, duration, distance,
  styleName, level, paths, fit, valid, sampleAt, clamp } from './Models'
import { RouteRow, Glass, Star, Glyph, say, secondary, ink, paper } from './Components'
import { TrailMap } from './TrailMap'
import { installed, downloaded, install, offlineRoute, displayGeometry, bookmarks, removeBundle } from './Offline'

interface Favorite {
  route_id: string
  available: boolean
  route?: Trail
}

@Component
export struct SavedView {
  @Prop start: number = 0
  navigate: Navigate = () => {}
  @State private tab: number = 0
  @State private marks: Place[] = []
  @State private saved: Trail[] = []
  @State private rows: Favorite[] = []
  @State private cursor: string = ''
  @State private message: string = ''
  @State private loading: boolean = false
  aboutToAppear(): void {
    this.tab = this.start
    this.reload()
  }
  private reload(): void {
    this.saved = downloaded()
    this.marks = bookmarks()
    if (this.tab === 1) this.refresh(false)
  }
  private async refresh(more: boolean): Promise<void> {
    if (this.loading) return
    if (!api.token || api.guest) { this.message = '登录后可查看收藏线路'; return }
    this.loading = true
    this.message = ''
    try {
      const page = JSON.parse(await api.get('hiking/me/favorites/?limit=30' +
        (more ? '&cursor=' + encodeURIComponent(this.cursor) : ''))) as Page<Favorite>
      this.rows = more ? this.rows.concat(page.items) : page.items
      this.cursor = page.next_cursor ?? ''
    } catch (_) { this.message = '加载失败，点击重试' }
    finally { this.loading = false }
  }
  private async clearItem(row: Favorite): Promise<void> {
    try {
      await api.delete('hiking/me/favorites/' + row.route_id + '/')
      this.rows = this.rows.filter((item: Favorite) => item.route_id !== row.route_id)
    } catch (_) { say('取消收藏失败') }
  }
  @Builder
  private empty() {
    Column({ space: 9 }) {
      Glyph({ name: this.tab === 0 ? 'download' : this.tab === 1 ? 'favorite' : 'heart', diameter: 53, color: secondary })
      Text(this.tab === 1 && this.message ? this.message : this.tab === 0 ? '还没有下载线路' : '还没有收藏')
        .fontSize(20).fontWeight(FontWeight.Bold).margin({ top: 10 })
      if (this.tab !== 1 || !this.message) {
        Text(this.tab === 0 ? '在线路详情下载指定版本，断网后可从这里打开。' :
          this.tab === 1 ? '在线路详情收藏，方便下次查找。' : '在地点详情点击爱心收藏。').fontColor(secondary).fontSize(14)
      }
    }.width('100%').padding({ top: this.tab === 0 ? 249 : 62 })
      .onClick(() => {
        if (this.tab === 1 && (!api.token || api.guest)) this.navigate('login', '')
        else this.reload()
      })
  }
  build() {
    Column() {
      Row() {
        Glass({ action: () => this.navigate('back', '') })
        Text(['离线下载', '收藏线路', '收藏地点'][this.tab]).fontSize(17).fontWeight(FontWeight.Bold)
          .layoutWeight(1).textAlign(TextAlign.Center)
        Blank().width(46)
      }.padding({ left: 16, right: 16 }).width('100%').height(58)
      Row() {
        ForEach(['已下载', '收藏线路', '收藏地点'], (name: string, i: number) => {
          Text(name).fontSize(13).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center).layoutWeight(1)
            .height(28).borderRadius(16).backgroundColor(this.tab === i ? Color.White : Color.Transparent)
            .id('saved-tab-'+i).onClick(() => {
              if (this.tab !== i) {
                this.getUIContext().animateTo({duration:190,curve:Curve.EaseOut}, () => {this.tab = i})
                this.reload()
              }
            })
        })
      }.padding(2).margin({ top: 8, bottom: 10 }).width('92%').backgroundColor('#EEEEF0').borderRadius(18)
      List() {
        if (this.tab === 0) {
          ForEach(this.saved, (t: Trail) => {
            ListItem() { RouteRow({ trail: t, saved: true, navigate: this.navigate }) }
          }, (t: Trail) => t.version_id)
        } else if (this.tab === 1) {
          ForEach(this.rows, (item: Favorite, i: number) => {
            ListItem() {
              if (item.available && item.route) {
                RouteRow({ trail: item.route, index: i, navigate: this.navigate })
              } else {
                Row() {
                  Text('线路已下架').fontColor(secondary).layoutWeight(1)
                  Text('取消收藏').fontColor(ink).onClick(() => this.clearItem(item))
                }.height(60)
              }
            }
          }, (item: Favorite) => item.route_id)
          if (this.loading) {
            ListItem() { LoadingProgress().width(32).height(32) }
          } else if (this.cursor) {
            ListItem() { Text('加载更多').height(50).fontColor(ink).onClick(() => this.refresh(true)) }
          }
        } else {
          ForEach(this.marks, (p: Place) => {
            ListItem() {
              Text(p.name + '   ›').height(68).width('100%').fontWeight(FontWeight.Medium)
                .onClick(() => this.navigate('place', p.id))
            }
          }, (p: Place) => p.id)
        }
        if ((this.tab === 0 && !this.saved.length) || (this.tab === 1 && !this.rows.length && !this.loading) ||
          (this.tab === 2 && !this.marks.length)) {
          ListItem() { this.empty() }
        }
      }.layoutWeight(1).padding({ left: 18, right: 18 }).width('100%')
        .backgroundColor(this.tab === 0 ? Color.White : paper)
    }.padding({ top: 49, bottom: 20 }).height('100%').width('100%')
  }
}

@Component
struct Elevation {
  @Prop @Watch('resetSelection') profile: Sample[][] = []
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private mounted:boolean = false
  private selectedMeters?:number = undefined
  private end:number = 1
  private resetSelection():void { this.selectedMeters = undefined; this.draw() }
  private select(x:number):void {
    this.selectedMeters = clamp(x/Math.max(1,this.ctx.width),0,1)*this.end
    this.draw()
  }
  private draw():void {
    if (!this.mounted) return
    const c = this.ctx
    c.clearRect(0,0,c.width,c.height)
    const chosen = sampleAt(this.profile,this.selectedMeters)
    if (!chosen) return
    let lo = Infinity
    let hi = -Infinity
    this.end = 1
    for (const run of this.profile) {
      if (run.length < 2) continue
      for (const p of run) {
        lo = Math.min(lo,p.altitude_m)
        hi = Math.max(hi,p.altitude_m)
        this.end = Math.max(this.end,p.distance_m)
      }
    }
    const bottom = c.height-16
    const x = (p:Sample):number => c.width*p.distance_m/this.end
    const y = (p:Sample):number => 22+(bottom-22)*(hi-p.altitude_m)/(hi-lo+5)
    const paint = c.createLinearGradient(0,20,0,bottom)
    paint.addColorStop(0,'rgba(25,76,55,0.55)')
    paint.addColorStop(1,'rgba(25,76,55,0)')
    c.strokeStyle = ink
    c.lineWidth = 2
    c.fillStyle = paint
    for (const run of this.profile) {
      if (run.length < 2) continue
      c.beginPath()
      c.moveTo(x(run[0]),y(run[0]))
      for (let i=1;i<run.length;i++) c.lineTo(x(run[i]),y(run[i]))
      c.stroke()
      c.lineTo(x(run[run.length-1]),bottom)
      c.lineTo(x(run[0]),bottom)
      c.closePath()
      c.fill()
    }
    const selectedX = x(chosen)
    c.beginPath()
    c.lineWidth = 1.2
    c.moveTo(selectedX,19)
    c.lineTo(selectedX,bottom)
    c.stroke()
    c.fillStyle = ink
    c.beginPath()
    c.arc(selectedX,y(chosen),4,0,Math.PI*2)
    c.fill()
    c.font = 'bold 12px sans-serif'
    c.textAlign = 'center'
    c.fillText((chosen.distance_m/1000).toFixed(1)+' km · '+Math.round(chosen.altitude_m)+' m',clamp(selectedX,61,c.width-61),13)
    c.fillStyle = secondary
    c.font = '11px sans-serif'
    for (let i=0;i<5;i++) c.fillText((this.end*i/4000).toFixed(1)+(i===4?' km':''),clamp(c.width*i/4,13,c.width-22),c.height-3)
  }
  build() {
    if (sampleAt(this.profile)) {
      Canvas(this.ctx).width('100%').height(126).accessibilityText('线路海拔剖面')
        .onReady(() => { this.mounted = true; this.draw() })
        .onClick((e:ClickEvent) => this.select(e.x))
        .gesture(PanGesture({direction:PanDirection.Horizontal}).onActionUpdate((e:GestureEvent) => {
          if (e.fingerList.length) this.select(e.fingerList[0].localX)
        }))
    } else {
      Text(this.profile.length ? '海拔样本不足，暂无法绘制' : '暂无海拔数据').fontSize(15).fontColor(secondary)
    }
  }
}
let closeRouteOverlay:(()=>boolean)|undefined
export function routeBack():boolean {return closeRouteOverlay?closeRouteOverlay():false}

@Component
export struct RouteView {
  @Prop @Watch('reload') target: string = ''
  navigate: Navigate = () => {}
  @State private trail?: Trail = undefined
  @State private camera: Frame = new Frame()
  @State private strokes: Stroke[] = []
  @State private pins: Pin[] = []
  @State private message: string = ''
  @State private expanded: boolean = false
  @State private full: boolean = false
  @State private ready: boolean = false
  @State private saved: boolean = false
  @State private progress: number = -1
  @State private latest: number = 0
  private serial: number = 0
  private closeOverlay:()=>boolean=()=>{
    if(!this.full)return false
    this.full=false
    return true
  }
  aboutToAppear():void { closeRouteOverlay=this.closeOverlay;this.reload() }
  aboutToDisappear():void {
    if(closeRouteOverlay===this.closeOverlay) closeRouteOverlay=undefined
    this.serial++
  }
  private reload(): void { this.load() }
  private display(t: Trail): void {
    this.trail = t
    this.strokes = paths([t], true)
    this.camera = fit(this.strokes,undefined,266,143)
    const dots: Pin[] = []
    if (this.strokes.length) {
      const start = this.strokes[0].points[0]
      const last = this.strokes[this.strokes.length - 1].points
      const end = last[last.length - 1]
      const loop = Math.abs(start.lat - end.lat) + Math.abs(start.lon - end.lon) < 0.00025
      dots.push(new Pin('start', loop ? '起终点' : '起点', start))
      if (!loop) dots.push(new Pin('end', '终点', end))
    }
    t.waypoints?.forEach((w: Waypoint) => {
      if (valid(w.lat, w.lon)) dots.push(new Pin(w.id, w.name, new Point(w.lat!, w.lon!), '#D67C28'))
    })
    this.pins = dots
  }
  private async load(version: number = 0): Promise<void> {
    const request = ++this.serial
    this.message = ''
    this.ready = false
    const pair = this.target.split(':')
    try {
      const local = downloaded().find((t: Trail) => t.id === pair[0] && t.version_id === pair[1])
      const t = local && !version ? await offlineRoute(local) :
        JSON.parse(await api.get('hiking/routes/' + pair[0] + '/' + (version ? 'versions/' + version + '/' : ''))) as Trail
      if (request !== this.serial) return
      this.display(t)
      this.latest = Math.max(t.version_no, this.latest)
      this.saved = installed(t)
      if (t.demo && !t.geometry_object) return
      if (!local || version) {
        const verified = this.saved ? await offlineRoute(t) : undefined
        t.geometry = verified?.geometry ?? (t.geometry_object ? await displayGeometry(t) : t.geometry)
        if (request !== this.serial) return
        this.display(t)
      }
      this.ready = !t.demo && this.strokes.length > 0
    } catch (e) {
      if (request === this.serial) {
        this.message = !this.trail ? '线路加载失败' : this.trail.demo && this.strokes.length > 0 ? '' : '完整轨迹暂不可用'
      }
    }
  }
  private async download(t: Trail): Promise<void> {
    if (this.progress >= 0 || t.demo) return
    this.progress = 0
    try {
      const route = await install(t, (value: number) => { this.progress = Math.round(value * 100) })
      if (this.trail?.version_id === t.version_id) {
        this.display(route)
        this.saved = true
        this.ready = true
        this.message = ''
      }
      say('已下载线路')
    } catch (_) { say('下载未完成，重试时会校验已有文件') }
    finally { this.progress = -1 }
  }
  private remove(t: Trail): void {
    AlertDialog.show({ title: '删除离线线路？', message: t.title + '  ·  版本 ' + t.version_no,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', fontColor: '#D6443E', action: () => {
        try { removeBundle(t); this.saved = false; say('已删除') } catch (_) { say('删除失败') }
      } }
    })
  }
  private directions(t:Trail):void {
    const start = t.waypoints?.find((w:Waypoint) => w.category === 'start' && valid(w.lat,w.lon))
    const point = start ? new Point(start.lat!,start.lon!) : this.strokes[0]?.points[0]
    if (t.demo || !this.ready || !point) return
    const location = point.lat + ',' + point.lon
    const ctx = getContext(this) as common.UIAbilityContext
    ctx.startAbility({action:'ohos.want.action.viewData',uri:'geo:'+location+'?q='+location+'('+encodeURIComponent(start?.name || t.title)+')'})
      .catch(() => say('暂时无法打开地图'))
  }
  private share(t:Trail):void {
    const text=[t.title,t.destination_name || '', '第 '+t.version_no+' 版',distance(t)+' km · '+level(t),
      t.demo?'示意线路 · 不可用于实地参考':'',t.description || ''].filter((v:string)=>v.length>0).join('\n')
    showRouteShare(getContext(this) as common.UIAbilityContext,t.title,text).catch(()=>{
      this.getUIContext().showAlertDialog({title:'暂时无法打开系统分享',message:'可复制线路摘要后手动分享。',
        primaryButton:{value:'取消',action:()=>{}},secondaryButton:{value:'复制摘要',action:()=>this.copySummary(t)}})
    })
  }
  private copySummary(t: Trail): void {
    const text = t.title + ' · ' + distance(t) + ' km · ' + level(t) + '\n' + (t.description ?? '')
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text))
      .then(() => say('已复制线路摘要')).catch(() => say('复制失败'))
  }
  @Builder
  private stat(value: string, unit: string, caption: string) {
    Column({ space: 4 }) {
      Row({ space: 4 }) {
        Text(value).fontWeight(FontWeight.Bold).fontSize(unit ? 23 : 17)
          .maxFontSize(unit ? 23 : 17).minFontSize(11).maxLines(1).flexShrink(1)
        if (unit) { Text(unit).fontColor(secondary).fontSize(15) }
      }
      Text(caption).fontColor(secondary).fontSize(12)
    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
  }
  @Builder
  private mapCard() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      TrailMap({ frame: this.camera, strokes: this.strokes, pins: this.pins, interactive: this.full,
        select: (id: string) => {
          const p = this.trail?.waypoints?.find((w: Waypoint) => w.id === id)
          if (p) say(p.description || p.name)
        } })
      Glass({ name: this.full ? 'close' : 'expand', label: this.full ? '缩小地图' : '展开地图', diameter: 40,
        action: () => { this.full = !this.full } }).id('route.expand').margin({right:12,bottom:this.full?36:12})
    }.height(this.full ? '100%' : 215).width('100%').borderRadius(this.full ? 0 : 21).clip(true)
  }
  @Builder
  private details(t: Trail) {
    Scroll() {
      Column({ space: 16 }) {
        Row({ space: 10 }) {
          Text(t.title).fontSize(25).fontWeight(FontWeight.Bold).constraintSize({ maxWidth: '82%' })
          Text(level(t)).fontColor(ink).fontSize(12).fontWeight(FontWeight.Medium)
            .backgroundColor('#E4F0DE').padding({ left: 10, right: 10, top: 5, bottom: 5 }).borderRadius(15)
        }.margin({ top: 20 })
        Text([t.destination_name ?? '', styleName(t)].filter((v: string) => v.length > 0).join(' · '))
          .fontColor(secondary).fontSize(15).margin({ top: -10 })
          .onClick(() => { if (t.destination_id) this.navigate('place', t.destination_id) })
        Row() {
          this.stat(distance(t), 'km', '全程')
          this.stat(t.ascent_m != null ? String(Math.round(t.ascent_m)) : '—', 'm', '爬升')
          this.stat(duration(t.estimated_duration_s), '', '参考用时')
        }.width('100%')
        if (t.demo) {
          Text('ⓘ  示意线路 · 不可用于实地参考').fontSize(13).fontColor(secondary)
        }
        if (t.coverage && t.coverage !== 'complete') { Text('部分线路').fontColor('#C66918').fontSize(13) }
        if (this.message) {
          Column({space:8}) {
            Text(this.message).fontColor(secondary).fontSize(13)
            Text('重新加载').fontColor(secondary).fontSize(14).onClick(() => this.load(t.version_no))
          }.alignItems(HorizontalAlign.Start).margin({top:-7})
        }
        if (this.strokes.length) { this.mapCard() }
        else { Text('暂无可显示的轨迹').fontColor(secondary) }
        if (t.elevation_profile?.length) {
          Elevation({ profile: t.elevation_profile })
        } else { Text('暂无海拔数据').fontColor(secondary).fontSize(14) }
        Row() {
          Text('线路说明').fontSize(17).fontColor(ink)
          Blank()
          Text(this.expanded ? '⌄' : '›').fontSize(24)
        }.width('100%').height(42).onClick(() => { this.getUIContext().animateTo({duration:220,curve:Curve.EaseOut},()=>{this.expanded = !this.expanded}) })
        if (this.expanded) {
          Text(t.description?.replace('开发样本。','').trim() || '暂无说明').fontSize(15).lineHeight(23)
          ForEach(t.waypoints ?? [], (w: Waypoint) => {
            Text(w.name + (w.description ? '\n' + w.description : '')).lineHeight(22).fontSize(15)
          })
        }
        if (!t.demo) {
          Text(this.saved ? '删除离线线路' : this.progress >= 0 ? '下载中 ' + this.progress + '%' : '下载离线线路')
            .fontColor(ink).height(48).onClick(() => {
              if (this.saved) this.remove(t)
              else this.download(t)
            })
        }
        if (this.latest > 1) {
          Row({ space: 14 }) {
            if (t.version_no > 1) {
              Text('上一版').fontColor(ink).onClick(() => this.load(t.version_no - 1))
            }
            Text('版本 ' + t.version_no).fontColor(secondary)
            if (t.version_no < this.latest) {
              Text('下一版').fontColor(ink).onClick(() => this.load(t.version_no + 1))
            }
          }.height(44)
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 16, right: 16, bottom: 40 })
    }.layoutWeight(1).align(Alignment.Top)
    Row({space:9}) {
      if (!t.demo) {
        Glass({name:'download',label:'离线使用',action:() => {
          if (this.saved) this.remove(t)
          else this.download(t)
        }})
        if (this.ready) {
          Button('去起点').height(46).fontColor(ink).backgroundColor('#E6EFE9').onClick(() => this.directions(t))
        }
      }
      Button() {
        Row({space:6}) {
          LineIcon({name:'history',side:18,tint:'#FFFFFF'})
          Text('设为参考线').fontSize(16).fontColor(Color.White)
        }
      }.layoutWeight(1).height(48).backgroundColor(ink)
        .enabled(this.ready && !t.demo && (t.version_no === this.latest || this.saved))
        .opacity(this.ready && !t.demo && (t.version_no === this.latest || this.saved) ? 1 : 0.54)
        .onClick(() => this.navigate('recording',this.saved ? t.version_id : t.id)).id('hikingRoute.useAsReference')
    }.width('100%').padding({top:10,bottom:35,left:16,right:16}).backgroundColor('#F6F6F6')
  }
  build() {
    Column() {
      if (this.full) {
        this.mapCard()
      } else {
        Row() {
          Glass({ action: () => this.navigate('back', '') })
          Blank()
          if (this.trail) {
            Row({ space: 6 }) {
              Star({ routeId: this.trail.id, navigate: this.navigate, diameter: 24 })
              Stack() { Glyph({ name: 'share' }) }.height(46).width(42)
                .accessibilityText('分享线路').id('route.share').onClick(() => this.share(this.trail!))
              Stack() { Glyph({ name: 'info' }) }.height(46).width(42)
                .accessibilityText('线路信息').onClick(() => {
                  AlertDialog.show({ title: this.trail!.title, message: '版本 ' + this.trail!.version_no + '\n' +
                    (this.trail!.description || '暂无说明'), confirm: { value: '完成', action: () => {} } })
                })
            }.backgroundColor('#FAFAFA').borderRadius(24).border({ width: 0.6, color: '#34000000' })
          }
        }.width('100%').height(58).padding({ left: 16, right: 16 })
        if (this.trail) { this.details(this.trail) }
        else if (this.message) {
          Text('线路加载失败，重试').fontColor(ink).margin(30).onClick(() => this.reload())
        } else { LoadingProgress().width(34).height(34) }
      }
    }.padding({ top: this.full ? 0 : 49 }).width('100%').height('100%')
  }
}
