import { fileIo as fs, fileUri } from '@kit.CoreFileKit'
import { api } from '../core/Api'
import { Navigate, MUTE, PINE } from '../core/Theme'
import { Hike, session } from '../recording/Session'
import { backup } from '../recording/Cloud'
import { Point } from '../recording/Track'

function two(n:number):string { return String(n).padStart(2,'0') }

@Component
export struct RecentHike {
  record:Hike = new Hike()
  navigate:Navigate = () => {}
  update:()=>void = () => {}
  @State private photos:string[] = []
  @State private title:string = ''
  @State private when:string = ''
  @State private metrics:string = ''
  @State private busy:boolean = false
  @State private status:string = ''
  private canvas:CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private disposed:boolean = false

  aboutToAppear():void {
    const h = this.record
    this.disposed = false
    const d = new Date(h.start)
    const day = (d.getMonth()+1)+'月'+d.getDate()+'日'
    this.title = h.title || h.route || (h.activity==='徒步' ? day+' 徒步' : h.activity)
    this.when = d.getFullYear()+'年'+day+' '+two(d.getHours())+':'+two(d.getMinutes())
    const secs = Math.floor(h.active/1000)
    const clock = Math.floor(secs/3600)+':'+two(Math.floor(secs/60)%60)+':'+two(secs%60)
    this.metrics = (h.totals.meters/1000).toFixed(2)+' km  '+
      (h.totals.elevated ? '↗ '+Math.round(h.totals.ascent)+' m  ' : '')+'◷ '+clock
    this.status = h.cloudRevision > 0 && !h.reviewPending ? '' :
      (session.sync.since && h.start >= session.sync.since ? '待同步' : h.reviewPending ? '同步暂停' : '仅本机')
    const paths = (h.album ?? []).slice()
    for (const mark of h.marks) {
      for (const shot of mark.shots) if (!paths.includes(shot.path)) paths.push(shot.path)
    }
    try {
      this.photos = paths.filter((p:string) => session.ownsPhoto(p) && fs.accessSync(p)).map((p:string) => fileUri.getUriFromPath(p))
    } catch (_) { this.photos = [] }
  }
  aboutToDisappear():void { this.disposed = true }

  private preview():void {
    if (this.record.owner!==api.userId || this.disposed || !/^[a-f0-9-]{36}$/i.test(this.record.id)) return
    try {
      const points = session.read(this.record)
      if (!points.length) return
      const stride = Math.max(1,Math.ceil(points.length/600))
      let north=-90,south=90,east=-180,west=180
      points.forEach((p:Point) => {
        north=Math.max(north,p.lat); south=Math.min(south,p.lat)
        west=Math.min(west,p.lon); east=Math.max(east,p.lon)
      })
      const lonScale = Math.cos((north+south)*Math.PI/360)
      const zoom = 58/Math.max(0.000001,north-south,(east-west)*lonScale)
      const c = this.canvas
      c.strokeStyle=PINE
      c.lineCap='round'
      c.lineJoin='round'
      c.lineWidth=2
      c.beginPath()
      points.forEach((p:Point,i:number) => {
        const first = !i || points[i-1].segment!==p.segment
        if (!first && i%stride && i+1<points.length && points[i+1].segment===p.segment) return
        const x=38+(p.lon-(east+west)/2)*lonScale*zoom
        const y=38+((north+south)/2-p.lat)*zoom
        if (first) c.moveTo(x,y)
        else c.lineTo(x,y)
      })
      c.stroke()
    } catch (_) { this.status = '轨迹暂不可用' }
  }
  private detail():void { this.navigate('history',this.record.id) }
  private generate():void {
    if (this.busy || this.record.owner!==api.userId || this.disposed) return
    try {
      const route = new Hike()
      route.title=this.title
      route.end=Date.now()
      route.imported=true
      route.totals=this.record.totals
      session.importRecord(route,session.read(this.record))
      this.navigate('history',route.id)
    } catch (_) { this.status='未能生成线路' }
  }
  private sync():void {
    if (!api.token || api.guest) { this.navigate('login',''); return }
    if (this.busy || this.record.owner!==api.userId || this.disposed) return
    AlertDialog.show({
      title:'同步到当前账号？',message:'轨迹、沿途标记和原始照片将私密上传。照片可能含有定位信息。请确认网络环境。',
      primaryButton:{value:'取消',action:() => {}},
      secondaryButton:{value:'上传',action:() => this.upload()}
    })
  }
  private async upload():Promise<void> {
    if (this.busy || this.record.owner!==api.userId || this.disposed) return
    this.busy=true
    this.status='同步中'
    try {
      await backup(this.record,session.read(this.record),getContext(this).cacheDir)
      this.status=''
      if (!this.disposed && this.record.owner===api.userId) this.update()
    } catch (_) { this.status='同步失败' }
    finally { this.busy=false }
  }
  private choices():MenuElement[] {
    const actions:MenuElement[] = [{value:'活动详情',action:() => this.detail()}]
    if (this.record.count>1) actions.push({value:'生成线路',action:() => this.generate()})
    actions.push({value:'私密同步',action:() => this.sync()})
    return actions
  }
  build() {
    Row({space:10}) {
      if (this.photos.length) {
        Swiper() {
          ForEach(this.photos,(uri:string) => {
            Image(uri).width(76).height(76).objectFit(ImageFit.Cover).onClick(() => this.detail())
          })
        }.width(76).height(76).borderRadius(14).clip(true).indicator(false).loop(false)
      } else if (this.record.count>1) {
        Canvas(this.canvas).width(76).height(76).backgroundColor('#EDF0F3').borderRadius(14)
          .onReady(() => this.preview()).onClick(() => this.detail())
      }
      Column({space:5}) {
        Row({space:8}) {
          Text(this.title).fontSize(17).fontWeight(FontWeight.Bold).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
            .layoutWeight(1)
          if (this.status) { Text(this.status).fontSize(12).fontColor(MUTE) }
        }
        Text(this.when).fontSize(15).fontColor(MUTE)
        Text(this.metrics).fontSize(12).fontWeight(FontWeight.Medium)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).onClick(() => this.detail())
      Text('•••').fontColor(PINE).width(44).height(44).textAlign(TextAlign.Center)
        .accessibilityText('活动操作').bindMenu(this.choices()).enabled(!this.busy)
    }.width('100%').padding({bottom:10})
  }
}
