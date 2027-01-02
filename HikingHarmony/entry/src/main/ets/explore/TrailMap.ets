import { badgeContent,browseBadge } from './MapBadge'
import { segmentDistance } from './LiveTracks'
import lazy { AMapLayer } from './AMapLayer'
import { AnimatorResult } from '@kit.ArkUI'
import { DisplayPoint, Glide, MapAxes, zoomAt } from './ProviderGeometry'
import { Character, Look } from '../profile/Character'
import { image } from '@kit.ImageKit'
import { http } from '@kit.NetworkKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { Frame, Point, Pin, Stroke, projectX, projectY, clamp } from './Models'

// A read-only preview host may support HTTPS but expose no native PixelMap
// decoder or file cache. Feed its image renderer the original encoded bytes.
function inlineTile(bytes: Uint8Array, satellite: boolean): string {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  let text = satellite ? 'data:image/jpeg;base64,' : 'data:image/png;base64,'
  for (let i = 0; i < bytes.length; i += 3) {
    const bits = (bytes[i] << 16) | ((bytes[i+1] || 0) << 8) | (bytes[i+2] || 0)
    text += alphabet.charAt(bits >> 18) + alphabet.charAt((bits >> 12) & 63) +
      (i+1 < bytes.length ? alphabet.charAt((bits >> 6) & 63) : '=') + (i+2 < bytes.length ? alphabet.charAt(bits & 63) : '=')
  }
  return text
}

// Preserve the satellite selector's native colors. In standard mode only, use
// a lighter, low-contrast color matrix for GIBS relief behind vector overlays.
// Filter the source pixels before compositing so tile edges cannot darken.
const reliefPalette = new ColorFilter([
  1.35, 0.55, -0.32, 120/255, 0,
  0.23, 0.43, -0.15, 210/255, 0,
  0.45,-1.33,  0.43, 237/255, 0,
  0, 0, 0, 1, 0
])
const unmodified = new ColorFilter([1,0,0,0,0, 0,1,0,0,0, 0,0,1,0,0, 0,0,0,1,0])

class Tile {
  id: string
  url: string
  left: number
  top: number
  size: number
  constructor(satellite: boolean, level: number, x: number, y: number, left: number, top: number, size: number) {
    this.id = (satellite ? 'gibs-' : 'osm-') + level + '-' + x + '-' + y
    this.url = satellite ?
      'https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/BlueMarble_ShadedRelief/default/GoogleMapsCompatible_Level8/' +
        level + '/' + y + '/' + x + '.jpeg' :
      'https://tile.openstreetmap.org/' + level + '/' + x + '/' + y + '.png'
    this.left = left
    this.top = top
    this.size = size
  }
}

// Public visible tiles only. Never forward the Hiking bearer token or prefetch regions.
@Component
struct TileView {
  @Prop @Watch('reloadTile') tile: Tile = new Tile(false, 0, 0, 0, 0, 0, 256)
  unavailable: () => void = () => {}
  @Prop relief: boolean = false
  @State src: string = ''
  @State private parentUrl: string = ''
  private factor: number = 1
  private quadrantX: number = 0
  private quadrantY: number = 0
  @State pixels?: image.PixelMap = undefined
  private job?: http.HttpRequest
  private alive: boolean = false
  private current: string = ''
  aboutToAppear(): void { this.alive = true; this.reloadTile() }
  aboutToDisappear(): void { this.alive = false; this.resetTile() }
  private resetTile(): void {
    this.current = ''
    this.job?.destroy()
    this.job = undefined
    this.pixels?.release()
    this.pixels = undefined
    this.src = ''
    this.parentUrl = ''
  }
  // ArkUI Repeat can recycle a previously visible component for a different
  // tile. Ignore position-only changes, but invalidate the old image and its
  // outstanding requests as soon as the geographic tile key changes.
  private reloadTile(): void {
    if (!this.alive || this.current === this.tile.id) return
    this.resetTile()
    this.current = this.tile.id
    this.load()
  }
  private save(path:string,bytes:ArrayBuffer):void {
    const tmp = path + '.' + Math.random() + '.tmp'
    try {
      const file = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY)
      try {
        if (fs.writeSync(file.fd, bytes) !== bytes.byteLength) return
      } finally { fs.closeSync(file) }
      fs.renameSync(tmp, path)
    } finally {
      if (fs.accessSync(tmp)) fs.unlinkSync(tmp)
    }
  }
  // Use only OSM parent tiles already on disk, never issue extra network
  // requests for them. Each child shows its exact Web Mercator quadrant.
  private lowerDetail(root:string,key:string):void {
    if (!key.startsWith('osm-')) return
    const parts = key.split('-')
    const z = Number(parts[1])
    const x = Number(parts[2])
    const y = Number(parts[3])
    for (let delta = 1; delta <= Math.min(z-1,2); delta++) {
      const n = Math.pow(2,delta)
      const path = root + '/osm-' + (z-delta) + '-' + Math.floor(x/n) + '-' + Math.floor(y/n)
      if (!fs.accessSync(path) || !(fs.statSync(path).size > 0)) continue
      this.factor = n
      this.quadrantX = x % n
      this.quadrantY = y % n
      this.parentUrl = 'file://' + path
      return
    }
  }
  private async load(skipCache:boolean = false): Promise<void> {
    if (this.job || !this.alive) return
    const key = this.tile.id
    const root = getContext(this).cacheDir + '/map-tiles'
    const path = root + '/' + key
    try {
      if (!fs.accessSync(root)) fs.mkdirSync(root, true)
      if (!skipCache && fs.accessSync(path)) {
        const stat = fs.statSync(path)
        if (stat.size > 0) {
          this.src = 'file://' + path
          if (Date.now() - stat.mtime * 1000 < 7 * 86400000) return
        }
      }
      if (!this.src) this.lowerDetail(root,key)
    } catch (_) { /* A read-only cache must not block visible tiles. */ }
    const request = http.createHttp()
    this.job = request
    try {
      const response = await request.request(this.tile.url, {
        header: { 'User-Agent': 'OnTrail-HarmonyOS/1.0 (cn.zhaodk.DreamHua)' },
        expectDataType: http.HttpDataType.ARRAY_BUFFER, maxLimit: 2000000, readTimeout: 12000
      })
      if (!this.alive || request !== this.job || key !== this.current) return
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) {
        if (!this.src) this.unavailable()
        return
      }
      const bytes = response.result as ArrayBuffer
      const satellite = key.startsWith('gibs-')
      const header = new Uint8Array(bytes)
      if (!(satellite ? header[0] === 255 && header[1] === 216 : header[0] === 137 && header[1] === 80)) {
        if (!this.src) this.unavailable()
        return
      }
      let source: image.ImageSource | undefined
      try {
        source = image.createImageSource(bytes)
        const size = (await source.getImageInfo()).size
        if (size.width > 1024 || size.height > 1024) return
        if (!size.width || !size.height) throw new Error('图片解码器不可用')
        const bitmap = await source.createPixelMap()
        if (!this.alive || request !== this.job || key !== this.current) { bitmap.release(); return }
        this.pixels = bitmap
      } catch (_) {
        if (this.alive && request === this.job && key === this.current) this.src = inlineTile(header, satellite)
      } finally { source?.release() }
      if (!this.alive || request !== this.job || key !== this.current) return
      try { this.save(path,bytes) } catch (_) { /* Keep in memory if storage is unavailable. */ }
    } catch (_) {
      if (this.alive && request === this.job && key === this.current && !this.src && !this.pixels) this.unavailable()
    } finally {
      if (this.job === request) { request.destroy(); this.job = undefined }
    }
  }
  build() {
    Stack() {
      if (this.pixels) {
        Image(this.pixels).width('100%').height('100%').objectFit(ImageFit.Fill)
          .colorFilter(this.relief ? reliefPalette : unmodified)
      } else if (this.src) {
        Image(this.src).width('100%').height('100%').objectFit(ImageFit.Fill)
          .colorFilter(this.relief ? reliefPalette : unmodified)
          .onError(() => {
            if (!this.src || !this.alive) return
            if (this.src.startsWith('data:')) { this.unavailable(); return }
            this.src = ''
            this.load(true)
          })
      } else if (this.parentUrl) {
        Image(this.parentUrl).width('100%').height('100%').objectFit(ImageFit.Fill)
          .scale({x:this.factor,y:this.factor,
            centerX:(100*this.quadrantX/(this.factor-1))+'%',centerY:(100*this.quadrantY/(this.factor-1))+'%'})
          .onError(() => { this.parentUrl = '' })
      }
    }.width('100%').height('100%').clip(true)
  }
}

@Component
export struct TrailMap {
  @Prop @Watch('target') frame: Frame = new Frame()
  @Prop @Watch('pathsChanged') strokes: Stroke[] = []
  @StorageProp('hiking.map.provider') @Watch('providerChanged') provider:string = 'native'
  @Prop pins: Pin[] = []
  @Prop livePerson?: Pin = undefined
  @Prop liveLook:Look = new Look(2)
  @Prop satellite: boolean = false
  @Prop hybrid: boolean = false
  @Prop rotatable: boolean = false
  @Prop interactive: boolean = true
  // -2 keeps the existing non-live style, -1 is the whole live overview.
  @Prop @Watch('renderLines') firstActive:number = -2
  lineTapped:(index:number)=>void = () => {}
  private tapX:number = 0
  private tapY:number = 0
  private tapStarted:number = 0
  private tapTimer:number = -1
  @Prop externalCredit: boolean = false
  @Prop creditInset: number = 15
  reliefChanged: (visible:boolean) => void = () => {}
  moved: (f: Frame) => void = () => {}
  rotated:(angle:number)=>void = () => {}
  private bearing:number = 0
  select: (id: string) => void = () => {}
  @State private fallback: boolean = false
  @State private camera: Frame = new Frame()
  @State private display?:Frame = undefined
  private convert?:DisplayPoint
  private axes:MapAxes = new MapAxes(0)
  private lineCache?:Stroke[]
  @State private wide: number = 0
  @State private high: number = 0
  private origin: Frame = new Frame()
  private pinchX:number = 0
  private pinchY:number = 0
  private animator?:AnimatorResult
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private ready: boolean = false

  aboutToAppear(): void { this.target() }
  aboutToDisappear():void { this.stopMotion();clearTimeout(this.tapTimer) }
  private target(): void {
    this.stopMotion()
    this.camera = new Frame(this.frame.lat, this.frame.lon, this.frame.zoom)
    if (this.externalCredit && this.fallback) this.reliefChanged(this.useRelief())
    this.renderLines()
  }
  private providerChanged():void {
    this.stopMotion()
    this.axes = new MapAxes(0)
    this.bearing=0
    this.rotated(0)
    this.display = undefined
    this.convert = undefined
    this.pathsChanged()
  }
  private projected(frame:Frame,convert:DisplayPoint,angle:number):void {
    if (this.provider !== 'amap') return
    if (this.convert !== convert) this.lineCache = undefined
    this.axes = new MapAxes(angle)
    this.bearing=angle
    this.convert = convert
    this.display = frame
  }
  private pathsChanged():void {
    this.lineCache = undefined
    this.renderLines()
  }
  private paths():Stroke[] {
    const project = this.convert
    if (!project) return this.strokes
    // Convert each stored WGS84 point once, never per animation frame.
    if (!this.lineCache) this.lineCache = this.strokes.map((s:Stroke)=>new Stroke(s.points.map(project),s.color))
    return this.lineCache
  }
  private left(p: Point): number {
    const frame = this.display ?? this.camera
    const delta = projectX(p.lon) - projectX(frame.lon)
    return this.wide / 2 + (delta - Math.round(delta)) * frame.scale()
  }
  private top(p: Point): number {
    const frame = this.display ?? this.camera
    return this.high / 2 + (projectY(p.lat) - projectY(frame.lat)) * frame.scale()
  }
  private marker(pin: Pin):Position {
    if (this.provider === 'amap' && !this.display) return {x:-500,y:-500}
    const value = this.convert ? this.convert(pin.point) : pin.point
    const x = this.left(value)-this.wide/2
    const y = this.top(value)-this.high/2
    return { x:this.wide/2+this.axes.x(x,y), y:this.high/2+this.axes.y(x,y)+(pin.members.length || browseBadge(pin) ? 0 : 9) }
  }
  // Keep the geographic anchor fixed. Offset only the team control and draw
  // a leader to the public cell if a visitor or the destination occupies it.
  private badgeShift(pin:Pin):number {
    const mountain=pin.id==='mountain'
    if(!mountain&&!pin.id.startsWith('nearby:'))return 0
    const origin=this.marker(pin)
    const y=Number(origin.y)-22
    if(y<0||y>this.high)return 0
    const others=this.livePerson?this.pins.concat([this.livePerson]):this.pins
    const fixed=others.filter((other:Pin)=>!other.id.startsWith('nearby:'))
    const occupied:Position[]=[]
    for(const other of fixed){
      if(other.id===pin.id)continue
      const p=this.marker(other)
      const shift=other.id==='mountain'?this.badgeShift(other):0
      occupied.push({x:Number(p.x),y:Number(p.y)-22+shift})
    }
    const teams:Position[]=[]
    // Assign nearby teams in display order. Keep their real coordinates
    // unchanged and move only the badge along its vertical leader.
    const candidates=mountain?[pin]:others.filter((other:Pin)=>other.id.startsWith('nearby:'))
    const shifts=mountain?[0,-52,-104,52,104]:[0,52,-52,104,-104,156,-156,208,-208]
    for(const team of candidates){
      const p=this.marker(team)
      const px=Number(p.x),py=Number(p.y)-22
      if(py<0 || py>this.high)continue
      let chosen=0
      for(const distance of shifts){
        const candidate=py+distance
        if(candidate<24 || candidate>this.high-24)continue
        if(occupied.some((q:Position)=>Math.abs(Number(q.x)-px)<(mountain?46:107) &&
          Math.abs(Number(q.y)-candidate)<48))continue
        if(teams.some((q:Position)=>Math.abs(Number(q.x)-px)<165 &&
          Math.abs(Number(q.y)-candidate)<42))continue
        chosen=distance
        break
      }
      if(team.id===pin.id)return chosen
      teams.push({x:px,y:py+chosen})
    }
    return 0
  }
  private useRelief(): boolean {
    // Blue Marble's finest tile matrix is z8. Avoid magnifying one source
    // pixel over an entire trail at street zoom in the standard map view.
    return this.fallback && this.camera.zoom <= 10.5
  }
  private tiles(satellite: boolean): Tile[] {
    const z = clamp(Math.floor(this.camera.zoom), 1, satellite ? 8 : 18)
    const n = Math.pow(2, z)
    const size = this.camera.scale() / n
    const x0 = projectX(this.camera.lon) * n - this.wide / (2 * size)
    const y0 = projectY(this.camera.lat) * n - this.high / (2 * size)
    const result: Tile[] = []
    for (let x = Math.max(0, Math.floor(x0)); x < Math.min(n, x0 + this.wide / size); x++) {
      for (let y = Math.max(0, Math.floor(y0)); y < Math.min(n, y0 + this.high / size); y++) {
        result.push(new Tile(satellite, z, x, y, (x - x0) * size, (y - y0) * size, size))
      }
    }
    return result
  }
  private trackTouch(event:TouchEvent):void {
    if (this.firstActive === -2 || !this.interactive) return
    const point = event.changedTouches[0]
    if (!point) return
    if (event.type === TouchType.Down) {
      const second=this.tapTimer!==-1
      clearTimeout(this.tapTimer)
      this.tapTimer=-1
      if (second) {this.tapStarted=0;return}
      this.tapX=point.x
      this.tapY=point.y
      this.tapStarted=event.touches.length===1 ? Date.now() : 0
      return
    }
    if (!this.tapStarted) return
    if (event.type===TouchType.Cancel || event.touches.length>1 ||
        Math.hypot(point.x-this.tapX,point.y-this.tapY)>8 || Date.now()-this.tapStarted>350) {
      this.tapStarted=0
      return
    }
    if (event.type!==TouchType.Up) return
    this.tapStarted=0
    const x=point.x-this.wide/2
    const y=point.y-this.high/2
    const px=this.wide/2+x*this.axes.x(1,0)+y*this.axes.y(1,0)
    const py=this.high/2+x*this.axes.x(0,1)+y*this.axes.y(0,1)
    let best=12
    let index=-1
    this.paths().forEach((line:Stroke,i:number)=>{
      if (line.points.length<2) return
      let ax=this.left(line.points[0])
      let ay=this.top(line.points[0])
      for (let j=1;j<line.points.length;j++) {
        const bx=this.left(line.points[j])
        const by=this.top(line.points[j])
        const distance=segmentDistance(px,py,ax,ay,bx,by)
        if (distance<best) {index=i;best=distance}
        ax=bx
        ay=by
      }
    })
    // Leave double taps, panning, and pin selection to their existing handlers.
    if (index>=0) this.tapTimer=setTimeout(()=>{this.tapTimer=-1;this.lineTapped(index)},260)
  }

  private renderLines(): void {
    if (!this.ready) return
    const c = this.ctx
    c.clearRect(0, 0, c.width, c.height)
    c.lineCap = 'round'
    c.lineJoin = 'round'
    if (this.provider === 'amap') return
    c.save()
    if (this.rotatable && this.display) {
      const x = this.wide/2
      const y = this.high/2
      c.translate(x,y)
      c.transform(this.axes.x(1,0),this.axes.y(1,0),this.axes.x(0,1),this.axes.y(0,1),0,0)
      c.translate(-x,-y)
    }
    this.paths().forEach((s: Stroke,index:number) => {
      if (s.points.length < 2) return
      c.beginPath()
      c.moveTo(this.left(s.points[0]), this.top(s.points[0]))
      let x = Number.NaN
      let y = Number.NaN
      s.points.forEach((p: Point) => {
        const px = this.left(p)
        const py = this.top(p)
        if (Math.abs(px - x) + Math.abs(py - y) < 0.5) return
        c.lineTo(px, py)
        x = px
        y = py
      })
      const live = this.firstActive !== -2
      const muted = this.firstActive >= 0 && index < this.firstActive
      const active = this.firstActive >= 0 && !muted
      if (!muted) {
        c.lineWidth = active ? 9 : live ? 7 : 6
        c.strokeStyle = '#F9FFFFFF'
        c.stroke()
      }
      c.lineWidth = active ? 5.5 : live && !muted ? 4 : 3
      c.strokeStyle = s.color
      c.globalAlpha = muted ? 0.28 : 1
      c.stroke()
      c.globalAlpha = 1
      if (live) return
      c.beginPath()
      c.arc(this.left(s.points[0]), this.top(s.points[0]), 4, 0, 2 * Math.PI)
      c.fillStyle = s.color
      c.fill()
      c.lineWidth = 1.5
      c.strokeStyle = '#FFFFFF'
      c.stroke()
    })
    c.restore()
  }
  private stopMotion(commit:boolean = false):void {
    const animator = this.animator
    this.animator = undefined
    if (!animator) return
    animator.cancel()
    if (commit) this.moved(this.camera)
  }
  private motion(duration:number,step:(progress:number)=>void):void {
    this.stopMotion()
    if (!duration) { this.moved(this.camera); return }
    const animator = this.getUIContext().createAnimator({
      duration:duration,easing:'linear',delay:0,fill:'forwards',direction:'normal',iterations:1,begin:0,end:1
    })
    this.animator = animator
    animator.onFrame = (fraction:number)=>{
      if (this.animator !== animator) return
      step(1-Math.pow(1-fraction,3))
      this.renderLines()
    }
    animator.onFinish = ()=>{
      if (this.animator !== animator) return
      this.animator = undefined
      step(1)
      this.renderLines()
      this.moved(this.camera)
    }
    animator.play()
  }
  private glide(event:GestureEvent):void {
    if (!this.interactive) return
    const start = this.camera
    const drift = new Glide(event.velocityX,event.velocityY,this.wide,this.high)
    this.motion(drift.duration,(t:number)=>{this.camera = start.shift(drift.x*t,drift.y*t)})
  }
  private doubleTap(event:GestureEvent):void {
    if (!this.interactive || !event.fingerList.length) return
    const start = this.camera
    const x = event.fingerList[0].localX-this.wide/2
    const y = event.fingerList[0].localY-this.high/2
    this.motion(235,(t:number)=>{this.camera = zoomAt(start,Math.pow(2,t),x,y,x,y)})
  }
  @Builder
  private tileSurface() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.wide > 0 && this.high > 0) {
        // Public OSM can be unreachable on a regional network. Only after a failed
        // visible request, draw the same low-resolution GIBS layer as satellite
        // view behind the missing tiles, without hiding any successful OSM tiles.
        if (this.satellite || this.useRelief()) {
          Repeat<Tile>(this.tiles(true))
            .each((it: RepeatItem<Tile>) => {
              Stack() {
                TileView({ tile: it.item, relief: !this.satellite })
              }.width(256).height(256)
                .scale({ x: (it.item.size+0.5)/256, y: (it.item.size+0.5)/256, centerX:0, centerY:0 })
                .position({ x: it.item.left, y: it.item.top })
            }).key((tile: Tile) => tile.id)
        }
        if (!this.satellite) {
          Repeat<Tile>(this.tiles(false))
            .each((it: RepeatItem<Tile>) => {
              Stack() {
                if (this.fallback && !this.useRelief()) {
                  // A neutral empty tile, as in the iOS offline map. Retain the
                  // projected grid, actual track and markers, at the user's zoom.
                  Rect().width('100%').height('100%').fill('#F8F5EE').stroke('#DAD8D0').strokeWidth(0.6)
                }
                TileView({ tile: it.item, unavailable: () => { if (!this.fallback) { this.fallback = true; this.reliefChanged(this.useRelief()) } } })
              }.width(it.item.size + 0.5).height(it.item.size + 0.5)
                .position({ x: it.item.left, y: it.item.top })
            }).key((tile: Tile) => tile.id)
        }
      }
    }.width('100%').height('100%')
      .onTouch((e:TouchEvent)=>{if (e.type === TouchType.Down) this.stopMotion(true)})
      .gesture(GestureGroup(GestureMode.Exclusive,
        PinchGesture().onActionStart((e:GestureEvent)=>{
          this.origin = this.camera
          this.pinchX = e.pinchCenterX-this.wide/2
          this.pinchY = e.pinchCenterY-this.high/2
        })
          .onActionUpdate((e:GestureEvent)=>{
            if (!this.interactive) return
            this.camera = zoomAt(this.origin,e.scale,this.pinchX,this.pinchY,
              e.pinchCenterX-this.wide/2,e.pinchCenterY-this.high/2)
            this.renderLines()
          })
          .onActionEnd(() => { if (this.interactive) this.moved(this.camera) }),
        PanGesture({ fingers: 1 }).onActionStart(() => { this.origin = this.camera })
          .onActionUpdate((e: GestureEvent) => {
            if (!this.interactive) return
            this.camera = this.origin.shift(e.offsetX, e.offsetY)
            this.renderLines()
          })
          .onActionEnd((e:GestureEvent) => this.glide(e)),
        TapGesture({count:2}).onAction((e:GestureEvent)=>this.doubleTap(e))
      ))
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.provider === 'amap') {
        if (this.wide > 0 && this.high > 0) {
          AMapLayer({frame:this.camera, satellite:this.satellite, hybrid:this.hybrid, rotatable:this.rotatable, interactive:this.interactive,
            creditInset:this.creditInset, widthVp:this.wide,
            pins:this.pins, strokes:this.strokes, firstActive:this.firstActive,
            shift:(pin:Pin)=>this.badgeShift(pin),
            select:(id:string)=>{clearTimeout(this.tapTimer);this.tapTimer=-1;this.select(id)},
            projected:(frame:Frame,convert:DisplayPoint,angle:number)=>this.projected(frame,convert,angle),
            moved:(frame:Frame)=>{this.camera=frame;this.rotated(this.bearing);this.moved(frame)}})
        }
      } else {
        this.tileSurface()
      }
      Canvas(this.ctx).width('100%').height('100%')
        .onReady(() => { this.ready = true; this.renderLines() })
        .hitTestBehavior(HitTestMode.None)
      ForEach(this.provider === 'amap' ? [] : this.pins, (pin: Pin) => {
        if(pin.id==='mountain'||pin.id.startsWith('nearby:')){
          Row().width(1.25).height(Math.abs(this.badgeShift(pin))).backgroundColor(pin.id==='mountain'?'#99006348':'#995856D6')
            .position(this.marker(pin)).translate({y:Math.min(0,this.badgeShift(pin))-22})
            .hitTestBehavior(HitTestMode.None)
        }
        Column() {
          badgeContent(pin,this.wide)
        }.constraintSize({minHeight:(browseBadge(pin)||pin.id.startsWith('nearby:'))?44:0,minWidth:browseBadge(pin)?44:0})
          .justifyContent(FlexAlign.Center).position(this.marker(pin)).translate({y:this.badgeShift(pin)}).hitTestBehavior(HitTestMode.Transparent)
          .accessibilityText(pin.members.length > 1 ? '附近共 '+pin.members.length+' 人，查看名单' : pin.label)
          .markAnchor({ x: '50%', y: '100%' }).onClick(() => {clearTimeout(this.tapTimer);this.tapTimer=-1;this.select(pin.id)})
      }, (pin: Pin) => JSON.stringify(pin))
      // Keep a single animated marker, separate from clustered portraits.
      // Moving the map only changes its position, never recreates the mesh.
      if (this.livePerson) {
        Stack({alignContent:Alignment.Bottom}) {
          Row().width(38).height(5).borderRadius(3).backgroundColor('#30000000')
            .shadow({radius:4,color:'#47000000'}).margin({bottom:6})
          Character({look:this.liveLook,yaw:-12}).width(64).height(74)
        }.width(74).height(74).position(this.marker(this.livePerson)).markAnchor({x:'50%',y:'100%'})
          .offset({y:-2}).hitTestBehavior(HitTestMode.None).accessibilityText(this.livePerson.label)
          .id('live.selectedHiker')
      }
      if (!this.externalCredit && this.provider !== 'amap') {
        Text(this.satellite ? 'NASA GIBS' : this.useRelief() ? 'NASA GIBS · 简略底图  © OpenStreetMap contributors' : this.fallback ? '© OpenStreetMap contributors · 部分地图未加载' : '© OpenStreetMap contributors')
          .fontSize(9).fontColor('#555A52').backgroundColor('#CFFFFFFF')
          .position({ x: 4, y: Math.max(0, this.high - this.creditInset) }).hitTestBehavior(HitTestMode.None)
      }
    }.width('100%').height('100%').clip(true).backgroundColor('#F8F5EE')
      .onTouch((event:TouchEvent)=>this.trackTouch(event))
      .onAreaChange((_old, next) => {
        this.wide = Number(next.width)
        this.high = Number(next.height)
        this.renderLines()
      })
  }
}
