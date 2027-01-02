// Delay loading the native SDK (including its transitive modules) until the
// user opts in and this device has the correct key and CPU architecture.
import { deviceInfo } from '@kit.BasicServicesKit'
import lazy { AMap, CameraPosition, CameraUpdateFactory, CoordinateConverter, CoordType, LatLng,
  MapsInitializer, MapType, MapView, MapViewComponent, MapViewManager, OnCameraChangeListener } from '@amap/amap_lbs_map3d'
import lazy { AMapPrivacyAgreeStatus, AMapPrivacyInfoStatus, AMapPrivacyShowStatus } from '@amap/amap_lbs_common'
import { amapKey, mapUnavailable, registerMapRevoke } from '../core/MapProvider'
import ArrayList from '@ohos.util.ArrayList'
import { badgeContent,browseBadge,isBrowseId } from './MapBadge'
import lazy { Marker, MarkerOptions, Polyline, PolylineOptions, LineCapType, LineJoinType, BitmapDescriptor, BitmapDescriptorFactory } from '@amap/amap_lbs_map3d'
import { Frame, Point, Pin, Stroke, clamp, valid } from './Models'
import { DisplayPoint, displayZoom, sameView, screenAngle, wgsCenter } from './ProviderGeometry'

interface NativePin {
  marker?:Marker
  id:string
  lat:number
  lon:number
  texture:string
}
interface NativeLine {
  line:Polyline
  signature:string
  width:number
  color:number
}

let nextMapID:number = 0
let consentUsers:number = 0
let withdraw: (()=>void) | undefined
function revokeConsent():void {
  if (consentUsers || !withdraw || AppStorage.get<string>('hiking.map.provider') !== 'native') return
  try { withdraw();withdraw=undefined } catch (_) { /* the SDK is already inactive */ }
}

// One manager for the process, one unique view/callback pair per mounted map.
// A route preview and a live map can coexist while a sheet is being dismissed.
@Component
export struct AMapLayer {
  @Prop @Watch('target') frame:Frame = new Frame()
  @Prop @Watch('configure') satellite:boolean = false
  @Prop @Watch('configure') hybrid:boolean = false
  @Prop @Watch('configure') rotatable:boolean = false
  @Prop @Watch('configure') interactive:boolean = true
  @Prop @Watch('logo') creditInset:number = 15
  @Prop @Watch('resize') widthVp:number = 0
  @Prop @Watch('overlaysChanged') pins:Pin[] = []
  @Prop @Watch('overlaysChanged') strokes:Stroke[] = []
  @Prop @Watch('overlaysChanged') firstActive:number = -2
  select:(id:string)=>void = () => {}
  shift:(pin:Pin)=>number = () => 0
  private markers:Map<string,NativePin> = new Map()
  private lines:Map<string,NativeLine> = new Map()
  private icons:Map<string,Promise<BitmapDescriptor>> = new Map()
  private syncTimer:number = -1
  private retiring:Marker[] = []
  private retirementTimer:number = -1
  @StorageProp('hiking.map.foreground') @Watch('pauseOrResume') foreground:boolean = true
  projected:(frame:Frame,convert:DisplayPoint,angle:number)=>void = () => {}
  moved:(frame:Frame)=>void = () => {}
  @State private active:boolean = false
  @State private ready:boolean = false
  private name:string = 'hiking-map-'+(++nextMapID)
  private view?:MapView
  private manager?:MapViewManager
  private map?:AMap
  private converter?:CoordinateConverter
  private visible:boolean = true
  private running:boolean = false
  private granted:boolean = false
  private touched:boolean = false
  private sent?:Frame
  private correction:number = 0
  private calibrated:boolean = false
  private angle:number = 0
  private timer:number = -1
  private probe:number = -1

  aboutToAppear():void {
    // Only mounted after the user chooses AMap and accepts its disclosure.
    try {
      if (AppStorage.get<string>('hiking.map.provider') !== 'amap') return
      const key = amapKey().trim()
      if (!key) { this.fallback('未配置高德地图 Key'); return }
      if (!deviceInfo.abiList.includes('arm64')) { this.fallback('当前设备不支持高德地图引擎'); return }
      const context = this.getUIContext().getHostContext()
      if (!context) { this.fallback('无法访问当前地图窗口'); return }
      MapsInitializer.setApiKey(key)
      MapsInitializer.updatePrivacyShow(AMapPrivacyShowStatus.DidShow,AMapPrivacyInfoStatus.DidContain,context)
      MapsInitializer.updatePrivacyAgree(AMapPrivacyAgreeStatus.DidAgree,context)
      const app = context.getApplicationContext()
      withdraw = ()=>MapsInitializer.updatePrivacyAgree(AMapPrivacyAgreeStatus.NotAgree,app)
      registerMapRevoke(revokeConsent)
      this.granted = true
      consentUsers++
      this.converter = new CoordinateConverter(app)
      this.converter.from(CoordType.GPS)
      this.manager = MapViewManager.getInstance()
      this.manager.registerMapViewCreatedCallback(this.created)
      this.active = true
      this.waitForMap()
    } catch (_) { this.fallback('高德地图初始化失败，请检查应用签名与 Key') }
  }

  aboutToDisappear():void {
    this.active = false
    clearTimeout(this.syncTimer)
    clearTimeout(this.retirementTimer)
    this.retiring=[]
    this.lines.clear()
    this.icons.clear()
    this.markers.clear()
    clearTimeout(this.timer)
    clearTimeout(this.probe)
    try {
      this.manager?.unregisterMapViewCreatedCallback(this.created)
      if (this.running) this.view?.onPause()
    } finally {
      try { this.view?.onDestroy() } finally {
        this.releaseConsent()
        this.manager = undefined
        this.view = undefined
        this.map = undefined
        this.converter = undefined
        this.running = false
      }
    }
  }
  private releaseConsent():void {
    if (!this.granted) return
    this.granted = false
    consentUsers--
    // Popping a route preview is not a privacy decision. Revoke only once,
    // after the final SDK view has closed on an explicit provider change.
    revokeConsent()
  }

  private fallback(reason:string):void {
    clearTimeout(this.timer)
    clearTimeout(this.probe)
    this.active = false
    // Never log raw SDK errors, which may include the URL or application key.
    setTimeout(()=>{
      if (AppStorage.get<string>('hiking.map.provider') === 'amap') mapUnavailable(reason)
    },0)
  }
  private waitForMap():void {
    clearTimeout(this.timer)
    if (!this.ready && this.active && this.visible && this.foreground) {
      this.timer = setTimeout(()=>{
        if (this.active && !this.ready) this.fallback('高德地图加载超时，请检查网络、应用签名与 Key')
      },15000)
    }
  }
  private pauseOrResume():void {
    if (!this.active) return
    this.waitForMap()
    if (!this.view) return
    const visible = this.visible && this.foreground
    if (visible === this.running) return
    this.running = visible
    if (visible) this.view.onResume()
    else this.view.onPause()
  }
  private created = (view?:MapView, name?:string):void => {
    if (!this.active || name !== this.name || this.view) return
    if (!view) { this.fallback('无法创建高德地图'); return }
    try {
      this.view = view
      view.onCreate()
      this.pauseOrResume()
      view.getMapAsync((map:AMap)=>{
        if (!this.active || this.view !== view) return
        try {
          this.map = map
          this.configure()
          map.setOnMarkerClickListener((marker:Marker):boolean=>{
            if(!this.active || !this.interactive)return true
            let id=''
            this.markers.forEach((row:NativePin)=>{if(row.marker?.getId()===marker.getId())id=row.id})
            if(id && !id.startsWith('origin:'))this.select(id)
            return true
          })
          this.overlaysChanged()
          map.setOnCameraChangeListener(new OnCameraChangeListener(
            (position:CameraPosition)=>this.render(position,false),
            (position:CameraPosition)=>this.render(position,true)))
          map.setOnMapLoadedListener(()=>this.firstFrame(true))
          map.addOnMapReadyDelayListener(()=>this.firstFrame(true))
          this.target()
          this.firstFrame()
        } catch (_) { this.fallback('无法载入高德地图，请检查应用签名与 Key') }
      })
    } catch (_) { this.fallback('高德地图服务不可用') }
  }

  // Camera events can precede the first tile. Draw the route on those
  // events, but stop the loading indicator only when AMap signals a rendered
  // frame. Fallback for devices where the load listener is never delivered:
  // request the SDK render status and release its temporary image immediately.
  private firstFrame(rendered:boolean = false):void {
    if (!this.active || this.ready || !this.map) return
    clearTimeout(this.probe)
    const map = this.map
    const pos = map.getCameraPosition()
    if (pos?.target && pos.zoom>0 && valid(pos.target.latitude,pos.target.longitude)) {
      this.render(pos,false)
      if (rendered) {
        this.ready = true
        clearTimeout(this.timer)
        this.logo()
        return
      }
    }
    this.probe = setTimeout(()=>{
      if (this.ready || !this.active || map !== this.map) return
      if (!this.running) { this.firstFrame();return }
      try {
        map.getMapScreenShot({onMapScreenShot:(bitmap:PixelMap | undefined,status:number)=>{
          const complete = !!bitmap && status===1
          bitmap?.release()
          if (this.active && this.map===map) this.firstFrame(complete)
        }})
      } catch (_) { this.firstFrame() }
    },1500)
  }
  private logo():void {
    this.map?.getUiSettings()?.setLogoBottomMargin(Math.round(Math.max(6,this.creditInset)))
  }
  private configure():void {
    const map = this.map
    if (!map || !this.active) return
    const controls = map.getUiSettings()
    controls?.setZoomControlsEnabled(false)
    controls?.setScaleControlsEnabled(false)
    controls?.setCompassEnabled(false)
    controls?.setMyLocationButtonEnabled(false)
    controls?.setAllGesturesEnabled(this.interactive)
    // Only allow rotation on enabled views, and only after north-up calibration.
    controls?.setRotateGesturesEnabled(this.rotatable && this.interactive && this.calibrated)
    controls?.setTiltGesturesEnabled(false)
    this.logo()
    const type = this.satellite || this.hybrid ? MapType.MAP_TYPE_SATELLITE : MapType.MAP_TYPE_NORMAL
    if (map.getMapType() !== type) map.setMapType(type)
    map.showMapText(type === MapType.MAP_TYPE_NORMAL || this.hybrid)
  }

  private convert:DisplayPoint = (point:Point):Point => {
    if (!this.converter || !CoordinateConverter.isAMapDataAvailable(point.lat,point.lon)) return point
    this.converter.coord(new LatLng(point.lat,point.lon))
    const p = this.converter.convert()
    if (p && valid(p.latitude,p.longitude)) return new Point(p.latitude,p.longitude)
    return point
  }

  private target():void {
    if (!this.map || !this.active || (this.sent && sameView(this.sent,this.frame))) return
    const animate = this.ready && this.interactive && this.calibrated && !!this.sent
    this.touched = false
    this.sent = new Frame(this.frame.lat,this.frame.lon,this.frame.zoom)
    const center = this.convert(this.frame)
    const zoom = clamp(this.frame.zoom+this.correction,this.map.getMinZoomLevel(),this.map.getMaxZoomLevel())
    const update = CameraUpdateFactory.newLatLngZoom(new LatLng(center.lat,center.lon),zoom)
    if (animate) this.map.animateCamera(update,undefined,260)
    else this.map.moveCamera(update)
  }
  private resize():void {
    this.overlaysChanged()
    const position = this.map?.getCameraPosition()
    if (position) this.render(position,false)
  }
  private render(position:CameraPosition,finished:boolean):void {
    if (!this.active || !this.map || !position?.target || !(position.zoom > 0)) return
    const center = position.target
    if (!valid(center.latitude,center.longitude)) return
    if (!this.calibrated) {
      const region = this.map.getProjection()?.getVisibleRegion()
      if (region) {
        const actual = displayZoom(this.widthVp,region.nearLeft.longitude,region.nearRight.longitude)
        const offset = position.zoom-actual
        if (Number.isFinite(offset) && Math.abs(offset)<3) {
          this.correction = offset
          this.calibrated = true
          if (this.rotatable && this.interactive) this.map.getUiSettings()?.setRotateGesturesEnabled(true)
          if (!this.touched && Math.abs(offset)>0.01) {
            this.sent = undefined
            this.target()
            // Camera updates are asynchronous even when requested without
            // an animation. Keep the previous center visible in the meantime.
          }
        }
      }
    }
    const display = new Frame(center.latitude,center.longitude,position.zoom-this.correction)
    if (this.rotatable) {
      const visible = this.map.getProjection()?.getVisibleRegion()
      if (visible) {
        const a = visible.nearLeft
        const b = visible.nearRight
        const angle = screenAngle(new Point(a.latitude,a.longitude),new Point(b.latitude,b.longitude))
        if (Number.isFinite(angle)) this.angle = angle
      }
    }
    this.projected(display,this.convert,this.rotatable ? this.angle : 0)
    if(finished && this.pins.some((p:Pin)=>p.id==='mountain'||p.id.startsWith('nearby:')))this.overlaysChanged()
    // Programmatic camera updates never dismiss selected places or cancel
    // location following. Only a user gesture commits a new WGS84 viewport.
    if (finished && this.touched && this.interactive) {
      this.touched = false
      const wgs = wgsCenter(display,this.convert)
      this.sent = new Frame(wgs.lat,wgs.lon,display.zoom)
      this.moved(this.sent)
    }
  }
  private overlaysChanged():void {
    if (!this.active || !this.map || this.syncTimer!==-1) return
    this.syncTimer=setTimeout(()=>{
      this.syncTimer=-1
      if (!this.active || !this.map) return
      try {
        this.updateLines(this.map)
        this.updatePins(this.map)
      } catch (_) { this.fallback('高德地图覆盖物加载失败') }
    },0)
  }

  private coordinate(point:Point):LatLng {
    const p=this.convert(point)
    return new LatLng(p.lat,p.lon)
  }

  private updateLines(map:AMap):void {
    const live=this.firstActive!==-2
    const kept=new Set<string>()
    this.strokes.forEach((stroke:Stroke,index:number)=>{
      if(stroke.points.length<2)return
      const muted=this.firstActive>=0 && index<this.firstActive
      const active=this.firstActive>=0 && !muted
      const signature=JSON.stringify(stroke.points)
      let points:ArrayList<LatLng>|undefined=undefined
      const sync=(suffix:string,width:number,color:number,z:number):void=>{
        const key=index+suffix
        kept.add(key)
        const old=this.lines.get(key)
        if(old && old.signature===signature && old.width===width && old.color===color)return
        if(!points){
          points=new ArrayList<LatLng>()
          for(const point of stroke.points)points.add(this.coordinate(point))
        }
        if(old){
          if(old.signature!==signature)old.line.setPoints(points)
          old.line.setColor(color)
          old.line.setWidth(this.getUIContext().vp2px(width))
          old.width=width
          old.color=color
          old.signature=signature
          return
        }
        const options=new PolylineOptions().setWidth(this.getUIContext().vp2px(width)).setColor(color).setZIndex(z)
        options.setLineCapType(LineCapType.LineCapRound).setLineJoinType(LineJoinType.LineJoinRound).addAll(points)
        const line=map.addPolyline(options)
        if(!line)throw new Error('polyline')
        this.lines.set(key,{line,signature,width,color})
      }
      if(!muted)sync('outline',active?9:live?7:6,0xF9FFFFFF,index*2)
      const hex=stroke.color.replace('#','')
      const rgb=Number.parseInt(hex.slice(-6),16)
      const alpha=hex.length===8?Number.parseInt(hex.slice(0,2),16):255
      sync('line',active?5.5:live&&!muted?4:3,Math.round(alpha*(muted?0.28:1))*0x1000000+rgb,index*2+1)
    })
    this.lines.forEach((item:NativeLine,key:string)=>{
      if(!kept.has(key)){item.line.remove();this.lines.delete(key)}
    })
  }

  // AMap owns both the icon and its position. There is no ArkUI frame or
  // per-camera projection in the marker path. Reuse textures across pins.
  private updatePins(map:AMap):void {
    const kept=new Set<string>()
    const icons=new Set<string>()
    const pins=this.pins.slice()
    if(this.firstActive===-2){
      this.strokes.forEach((s:Stroke,i:number)=>{
        if(s.points.length>1)pins.push(new Pin('origin:'+i,'',s.points[0],s.color))
      })
    }
    pins.forEach((pin:Pin,index:number)=>{
      const key=pin.id.startsWith('cluster:')?'cell:'+pin.point.lat+','+pin.point.lon:pin.id
      const shift=this.shift(pin)
      const texture=JSON.stringify([pin.id.split(':')[0],pin.label,pin.color,pin.avatar,pin.style,
        pin.outfit,pin.members.length,this.widthVp,shift])
      kept.add(key)
      icons.add(texture)
      const old=this.markers.get(key)
      if(old){
        old.id=pin.id
        if(old.marker && (old.lat!==pin.point.lat || old.lon!==pin.point.lon)){
          old.marker.setPosition(this.coordinate(pin.point))
        }
        old.lat=pin.point.lat
        old.lon=pin.point.lon
        if(old.texture===texture)return
      }
      const row:NativePin={id:pin.id,lat:pin.point.lat,lon:pin.point.lon,texture,marker:old?.marker}
      this.markers.set(key,row)
      let icon=this.icons.get(texture)
      if(!icon){
        icon=this.snapshot(pin,shift)
        this.icons.set(texture,icon)
      }
      icon.then((descriptor:BitmapDescriptor)=>{
        if(!this.active || this.map!==map || this.markers.get(key)!==row)return
        const height=descriptor.getHeight()
        const offset=pin.id.startsWith('origin:')?5:pin.members.length||browseBadge(pin)?0:9
        const anchor=1-this.getUIContext().vp2px(8+offset+Math.max(0,shift))/height
        if(row.marker){
          row.marker.setTitle(pin.label)
          row.marker.setIcon(descriptor)
          row.marker.setAnchor(0.5,anchor)
        }else{
          const options=new MarkerOptions().setPosition(this.coordinate(new Point(row.lat,row.lon)))
            .setAnchor(0.5,anchor).setFlat(false).setIcon(descriptor).setTitle(pin.label).setInfoWindowEnable(false)
            .setZIndex(pin.id.startsWith('origin:')?0:100+index)
          options.setClickable(!pin.id.startsWith('origin:'))
          row.marker=map.addMarker(options)
          if(!row.marker)throw new Error('marker')
          if(this.retiring.length)this.releaseReplaced()
        }
      }).catch(()=>{
        if(this.active && this.markers.get(key)===row)this.fallback('高德地图标记加载失败')
      })
    })
    // A cluster split or merge changes IDs. Keep its old graphic visible,
    // without intercepting taps, until the replacement textures are ready.
    // Never defer removal of people, team locations or recording markers.
    const replacing=pins.some((pin:Pin)=>browseBadge(pin))
    this.markers.forEach((row:NativePin,key:string)=>{
      if(kept.has(key))return
      this.markers.delete(key)
      if(!row.marker)return
      if(replacing && isBrowseId(row.id)){
        row.marker.setClickable(false)
        this.retiring.push(row.marker)
      }else row.marker.remove()
    })
    this.releaseReplaced()
    this.icons.forEach((value:Promise<BitmapDescriptor>,key:string)=>{
      if(!icons.has(key))this.icons.delete(key)
    })
  }

  private releaseReplaced(force:boolean=false):void {
    if(!this.retiring.length)return
    if(!force){
      let pending=false
      this.markers.forEach((row:NativePin)=>{
        if(!row.marker && isBrowseId(row.id))pending=true
      })
      if(pending){
        if(this.retirementTimer===-1)this.retirementTimer=setTimeout(()=>this.releaseReplaced(true),350)
        return
      }
    }
    clearTimeout(this.retirementTimer)
    this.retirementTimer=-1
    this.retiring.forEach((marker:Marker)=>marker.remove())
    this.retiring=[]
  }

  private async snapshot(pin:Pin,shift:number):Promise<BitmapDescriptor>{
    // On busy devices capturing a newly built view before its node reaches
    // RenderService can return a null pixel map. Wait for the render fence,
    // retry transient failures without recreating the map or its camera.
    const remote=pin.avatar.startsWith('https://')
    for(const delay of (remote?[250,450,500]:[35,100,250])){
      if(!this.active)break
      let bitmap:PixelMap|undefined=undefined
      try{
        bitmap=await this.getUIContext().getComponentSnapshot().createFromBuilder(
          ()=>this.badge(pin,shift),delay,false,{waitUntilRenderFinished:true})
        if(!bitmap || !this.active)continue
        // A valid-sized snapshot can still be transparent during a cluster
        // transition. The center of every browse badge is an opaque pill.
        if(browseBadge(pin) && !this.hasBadgePixels(bitmap))continue
        const descriptor=await BitmapDescriptorFactory.fromPixelMap(bitmap)
        if(descriptor && descriptor.getHeight()>0 && descriptor.getWidth()>0)return descriptor
      }catch(_){
        // Retry the same texture, keeping any previous visible marker.
      }finally{bitmap?.release()}
    }
    throw new Error('marker snapshot unavailable')
  }

  private hasBadgePixels(bitmap:PixelMap):boolean {
    const size=bitmap.getImageInfoSync().size
    if(size.width<4 || size.height<1)return false
    const pixels=new ArrayBuffer(16)
    bitmap.readPixelsSync({pixels,offset:0,stride:16,region:{
      x:Math.floor(size.width/2)-2,y:Math.floor(size.height/2),size:{width:4,height:1}
    }})
    return new Uint8Array(pixels).some((value:number)=>value!==0)
  }

  build(){
    Stack() {
      if (this.active) {
        MapViewComponent({ mapViewName:this.name })
          .width('100%').height('100%')
          .hitTestBehavior(this.interactive ? HitTestMode.Default : HitTestMode.None)
          .onTouch((e:TouchEvent)=>{if (this.interactive && e.type===TouchType.Down) this.touched=true})
      }
      if (!this.ready) { LoadingProgress().width(28).height(28).hitTestBehavior(HitTestMode.None) }
    }.width('100%').height('100%')
      .onVisibleAreaChange([0],(visible:boolean)=>{this.visible=visible;this.pauseOrResume()})
  }
  @Builder
  private badge(pin:Pin,shift:number){
    Stack({alignContent:Alignment.Top}){
      if(shift!==0){
        Row().width(1.25).height(Math.abs(shift)).backgroundColor(pin.id==='mountain'?'#99006348':'#995856D6')
          .margin({top:22})
      }
      if(pin.id.startsWith('origin:')){
        Row().width(10).height(10).backgroundColor(pin.color).border({color:Color.White,width:1.5}).borderRadius(5)
      }else{
        Column(){
          badgeContent(pin,this.widthVp)
        }.constraintSize({minHeight:(browseBadge(pin)||pin.id.startsWith('nearby:')||pin.id==='mountain')?44:0,
          minWidth:browseBadge(pin)?44:0}).justifyContent(FlexAlign.Center)
          .margin({top:Math.max(0,shift),bottom:Math.max(0,-shift)})
      }
    }.padding(8)
  }
}
