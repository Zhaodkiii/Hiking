import { deviceInfo } from '@kit.BasicServicesKit'
import { Actor, Joint, Vec } from './TrailActing'
import { Scene, Node, LightType, NodeType } from '@kit.ArkGraphics3D'
import { image } from '@kit.ImageKit'
import { TrailMesh, TrailPart } from './TrailMesh'

export const colors: string[] = ['#FF831A','#268DE1','#F9D7A0','#729542','#B39AF0','#F9706E']
export const thumbnails:Resource[] = [$r('app.media.look_0'),$r('app.media.look_1'),$r('app.media.look_2'),
  $r('app.media.look_3'),$r('app.media.look_4'),$r('app.media.look_5'),$r('app.media.look_6')]
export const gearPictures:Resource[] = [$r('app.media.gear_0'),$r('app.media.gear_1'),$r('app.media.gear_2'),$r('app.media.gear_3')]
const presets: string[] = ['00023','12211','21332','21100','20432','10500','00123']

export class Look {
  style: number
  hair: number
  hat: number
  coat: number
  gear: number
  skill: number
  constructor(style: number = 0) {
    this.style = style
    const code = presets[style]
    this.hair = Number(code.charAt(0))
    this.hat = Number(code.charAt(1))
    this.coat = Number(code.charAt(2))
    this.gear = Number(code.charAt(3))
    this.skill = Number(code.charAt(4))
  }
}

export function normalized(v: Look): Look {
  const legacy = v.hair === 1 ? 1 : v.hair === 2 ? (v.gear === 3 ? 2 : 3) : 0
  const l = new Look(v.style >= 0 && v.style < 7 ? v.style : legacy)
  if (v.hair >= 0 && v.hair < 3) l.hair = v.hair
  if (v.hat >= 0 && v.hat < 3) l.hat = v.hat
  if (v.gear >= 0 && v.gear < 4) l.gear = v.gear
  if (v.skill >= 0 && v.skill < 6) l.skill = v.skill
  if (v.coat >= 0 && v.coat < 6) l.coat = v.coat
  return l
}

@Component
export struct Character {
  @Prop @Watch('dress') look: Look = new Look()
  @Prop @Watch('rotateModel') yaw: number = -12
  @Prop @Watch('nodChanged') nod:boolean = false
  @Prop @Watch('play') paused:boolean = false
  @Prop portrait:boolean = false
  @Prop detail:boolean = false
  @Prop thumbnail:boolean = false
  @State private frame?:image.PixelMap = undefined
  private retired?:image.PixelMap
  private raster?:TrailMesh
  private revision:number = 0
  private rendering:boolean = false
  private visible:boolean = false
  @StorageProp('hikingForeground') @Watch('play') active:boolean = true
  private motion:Actor = new Actor(0,2,0)
  private startAt:number = 0
  private nodAt:number = -1
  private visibleParts:Map<string,TrailPart> = new Map()
  @State private loaded: boolean = false
  private scene?: Scene
  private model?: TrailPart
  private parts: Map<string,TrailPart> = new Map()
  private gone: boolean = false
  private timer: number = -1

  private collect(node: Node): void {
    if (node.name === 'Hiker') this.model = new TrailPart(node)
    if (node.nodeType === NodeType.GEOMETRY) this.parts.set(node.name, new TrailPart(node))
    for (let i = 0; i < node.children.count(); i++) {
      const child = node.children.get(i)
      if (child) this.collect(child)
    }
  }

  async aboutToAppear(): Promise<void> {
    this.gone = false
    this.loaded = false
    // Scene.load can crash inside libscene on the API 20 phone emulator
    // before the Promise settles. This path never calls that driver.
    if (this.thumbnail || deviceInfo.sdkApiVersion < 20 ||
      (deviceInfo.sdkApiVersion === 20 && deviceInfo.productModel.toLowerCase() === 'emulator')) {
      if (this.thumbnail) {
        await new Promise<void>((resolve) => { setTimeout(resolve,50+this.look.gear*65) })
        if (this.gone) return
      }
      const raster = new TrailMesh()
      this.raster = raster
      try {
        const context = this.getUIContext().getHostContext()
        if (!context) throw new Error('形象页面已关闭')
        const model = await raster.open(context.resourceManager,this.parts)
        if (this.gone || raster !== this.raster) return
        this.model = model
        this.loaded = true
        this.dress()
        this.play()
      } catch (err) {
        console.error('TrailMesh open failed '+String(err).slice(0,140)+' stack='+((err as Error).stack ?? '').slice(0,320))
        raster.close()
        if (raster === this.raster) this.raster = undefined
      }
      return
    }
    try {
      const scene = await Scene.load($rawfile('hiker.glb'))
      if (this.gone) { scene.destroy(); return }
      this.scene = scene
      if (!scene.root) throw new Error('缺少模型根节点')
      this.collect(scene.root)
      if (!this.parts.size) throw new Error('缺少角色网格')
      const factory = scene.getResourceFactory()
      const cam = await factory.createCamera({name:'PortraitCamera'})
      const tilt = this.portrait ? 0.047 : Math.atan2(1.04,8.6)
      cam.position = this.portrait ? {x:0,y:0.47,z:10} : {x:0,y:1.04,z:8.6}
      cam.rotation = {x:-Math.sin(tilt/2),y:0,z:0,w:Math.cos(tilt/2)}
      cam.fov = this.portrait ? 0.2 : 16*Math.PI/180
      cam.clearColor = {r:0,g:0,b:0,a:0}
      cam.enabled = true
      const key = await factory.createLight({name:'Sun'},LightType.DIRECTIONAL)
      key.rotation = {x:-0.27,y:-0.22,z:0,w:0.937}
      key.intensity = 3.6
      key.enabled = true
      const fill = await factory.createLight({name:'Sky'},LightType.DIRECTIONAL)
      fill.rotation = {x:0.1,y:0.52,z:0,w:0.848}
      fill.intensity = 1.8
      fill.enabled = true
      if (this.gone) return
      this.dress()
      this.loaded = true
      this.play()
    } catch (_) {
      if (!this.gone) this.loaded = false
    }
  }
  private play():void {
    clearInterval(this.timer)
    if (!this.loaded || this.paused || !this.active || this.gone || !this.visible) return
    if (this.portrait || this.thumbnail) {
      if (!this.frame && this.raster && !this.rendering) this.pose()
      return
    }
    this.timer = setInterval(() => {
      if (!this.gone && this.loaded && !this.rendering) this.pose()
    },1000/(this.detail ? 30 : 20))
  }
  private nodChanged():void { this.nodAt = this.nod ? Date.now() : -1 }

  private apply(n:TrailPart,joint:Joint,x:number=1,y:number=1,z:number=1):void {
    const q = joint.rotation
    const p = joint.position
    n.rotation(q.x,q.y,q.z,q.w)
    n.position(p.x,p.y,p.z)
    n.scale(x,y,z)
  }
  private pose():void {
    const motion = this.motion
    const now = Date.now()
    if (this.thumbnail) {
      motion.torso = new Joint(new Vec(0,this.rise(),0))
      motion.head = motion.torso.restHead(this.look.hair)
      motion.load = motion.torso
      motion.pole = motion.torso
      motion.shoulders = motion.torso
      motion.smile = 0.84
    } else if (!this.portrait) motion.step((now-this.startAt)/1000,this.nodAt<0 ? -1 : (now-this.nodAt)/1000)
    else {
      // Freeze the face in a separate shoulder framing, independent of the full-body gesture.
      motion.torso = new Joint(new Vec(0,this.rise(),0))
      motion.head = motion.torso.portrait(this.look.style%2 ? -1 : 1)
      motion.load = motion.torso
      motion.smile = 0.96
      motion.brow = 0.39
      motion.glance = new Vec(this.look.style%2 ? 0.007 : -0.007,0,0)
    }
    const s = this.look.style
    const x = [1.06,0.93,0.9,1.09,0.76,0.81,0.89][s]
    const y = [0.99,1.02,1.09,1.04,0.87,0.89,0.93][s]
    const z = [1.02,1,1.01,1.06,0.86,0.89,0.94][s]
    const morph = !!this.raster && !this.portrait && !this.thumbnail
    if (this.raster) this.raster.expression(motion,s,this.rise())
    const head = motion.head.shift(new Vec(0,1.548*(1-y),0))
    this.visibleParts.forEach((n:TrailPart,key:string) => {
      if (key.startsWith('head:')) {
        if (key==='head:eyes' || key==='head:pupils') {
          const offset = key==='head:pupils' ? motion.glance : new Vec()
          const scaleY = morph ? motion.squint : motion.blink
          this.apply(n,head.shift(new Vec(offset.x*x,((1-scaleY)*1.552+offset.y*scaleY)*y,0)),x,y*scaleY,z)
        } else if (morph && (key==='head:brows' || key==='head:smile')) {
          this.apply(n,head.shift(new Vec(0,0,key==='head:brows' ? 0 : [0.001,0,0.002,0,0.011,0.008,0.009][s]*z)),x,y,z)
        } else if (key==='head:brows') {
          this.apply(n,head.shift(new Vec(0,motion.brow*0.018,-motion.brow*0.0052)),x,y,z)
        } else if (key==='head:smile') {
          const sy = this.portrait ? (s===4 ? 0.78 : 1.09) : 0.34 + motion.smile*(s===2 ? 1.20 : 0.79)
          this.apply(n,head.shift(new Vec(0,(s>=4 ? 1.436 : 1.46)*y*(1-sy),
            [0.001,0,0.002,0,0.011,0.008,0.009][s])),x*(this.portrait ? 1.09 : 0.82+motion.smile*0.24),y*sy,z)
        } else this.apply(n,head,x,y,z)
      } else if (key==='waveShoulder') this.apply(n,motion.reach)
      else if (key==='waveSleeves') this.apply(n,motion.forearm)
      else if (key==='waveHands') this.apply(n,motion.palm)
      else if (key.startsWith('rest')) this.apply(n,motion.rest)
      else if (key==='shoulders') this.apply(n,motion.shoulders)
      else if (key==='pole') this.apply(n,motion.pole,1,motion.poleLength,1)
      else if (key==='body' || key==='coat' || key==='trim') this.apply(n,motion.torso)
      else this.apply(n,motion.load)
    })
    if (this.raster) this.submit(this.raster)
  }

  // Never queue frames. Animation time comes from the Swift timeline rather
  // than a frame count, so a slow device can skip poses without drifting.
  private async submit(raster:TrailMesh):Promise<void> {
    if (this.rendering || this.gone || this.paused || !this.active || !this.visible) return
    const revision = this.revision
    this.rendering = true
    try {
      const next = await raster.frame(this.portrait,this.portrait || this.thumbnail ? 224 : this.detail ? 880 : 560)
      if (this.gone || this.paused || !this.active || !this.visible || revision !== this.revision) {
        await next.release()
      } else {
        // Image.syncLoad has consumed the previous frame by the next swap.
        // Retain one additional image across a compositor handoff.
        const old = this.retired
        this.retired = this.frame
        this.frame = next
        old?.release().catch(() => {})
      }
    } catch (err) {
      if (!this.gone && revision === this.revision) {
        this.loaded = false
        this.frame = undefined
        clearInterval(this.timer)
        console.error('TrailMesh frame failed '+String(err).slice(0,140)+' stack='+((err as Error).stack ?? '').slice(0,320))
      }
    } finally {
      this.rendering = false
      if (!this.gone && this.loaded && this.raster && revision !== this.revision) this.pose()
    }
  }
  aboutToDisappear(): void {
    this.gone = true
    ++this.revision
    this.raster?.close()
    this.raster = undefined
    this.retired?.release().catch(() => {})
    this.retired = undefined
    this.frame?.release().catch(() => {})
    this.frame = undefined
    clearInterval(this.timer)
    this.visibleParts.clear()
    this.parts.clear()
    this.scene?.destroy()
    this.scene = undefined
    this.model = undefined
  }
  private rise():number { return [0,0,0,0,0.33,0.28,0.21][this.look.style] }
  private rotateModel(): void {
    const half = this.portrait ? 0 : this.yaw * Math.PI / 360
    if (this.model) this.model.rotation(0,Math.sin(half),0,Math.cos(half))
  }
  private part(name:string, head:boolean = false, tint:string = '', tailored:boolean = true):void {
    const s = this.look.style
    const n = (tailored ? this.parts.get(name + s) : undefined) ?? this.parts.get(name)
    if (!n) return
    n.show(name,tint)
    this.raster?.show(n)
    if (name==='boots' || name==='rightBoot') {
      const side = name==='boots' ? -1 : 1
      const yaw = side*[0.18,0.11,0.13,0.2,0.16,0.23,0.15][s]
      const x = side*0.15
      n.rotation(0,Math.sin(yaw/2),0,Math.cos(yaw/2))
      n.position(x*(1-Math.cos(yaw)),0,x*Math.sin(yaw)+side*[0.05,-0.024,0.02,0.064,-0.093,0.129,-0.058][s])
    } else this.visibleParts.set((head ? 'head:' : '')+name,n)
  }
  private dress():void {
    if (!this.model) return
    ++this.revision
    this.raster?.reset()
    const l = this.look
    this.visibleParts.clear()
    this.motion = new Actor(l.style,l.gear,this.rise())
    this.startAt = Date.now()
    if (!this.raster) this.parts.forEach((part:TrailPart) => { if (part.node) part.node.visible = false })
    const faceHeight = [0.99,1.02,1.09,1.04,0.87,0.89,0.93][l.style]
    const radius = faceHeight*(l.hat ? 0.535 : 0.485) + (l.style === 5 && l.hair === 1 && !l.hat ? 0.028 : 0)
    const build = [[1.035,1.015,1.025],[0.94,0.97,0.97],[0.965,1.058,1],[0.98,0.912,0.98],
      [0.78,0.952,0.85],[0.8,0.92,0.83],[0.964,0.97,0.96]][l.style]
    const scale = this.portrait ? 1/(radius*build[1]) : 1
    this.model.scale(scale*build[0],scale*build[1],scale*build[2])
    const eye = [1.56,1.56,1.56,1.56,1.88,1.83,1.757][l.style]
    const extra = l.style===5 && l.hair===1 && !l.hat ? 0.035 : 0
    this.model.position(0,this.portrait ? -((eye+radius*0.095)*build[1]+extra)*scale : -1.08,0)
    this.rotateModel()
    const coat = colors[l.coat]
    const skin = ['#F5C7A8','#FFEEE3','#E9C6AA','#FFDAC4','#FFEBE6','#C89678','#E9C3A3'][l.style]
    if (!this.portrait) {
      for (const p of ['body','boots','rightBoot']) this.part(p)
    }
    this.part('trim')
    this.part('coat',false,coat)
    const pose = ['bare','hold','grip','hold'][l.gear]
    if (this.portrait) this.part('bareSleeves',false,coat)
    else if (l.gear === 0 && !this.thumbnail) {
      this.part('waveShoulder',false,coat)
      for (const side of ['wave','rest']) {
        this.part(side+'Hands',false,skin)
        this.part(side+'Sleeves',false,coat)
      }
    } else {
      this.part(pose+'Hands',false,skin)
      this.part(pose+'Sleeves',false,coat)
    }
    if (!this.portrait && pose === 'hold') this.part('shoulders',false,coat)
    if (!this.portrait && l.gear) this.part(['','camera','pole','map'][l.gear])
    if (this.portrait && (l.style===3 || l.style===5)) this.part('wink',true)
    else { this.part('eyes',true); this.part('pupils',true) }
    for (const p of ['smile','brows','features']) this.part(p,true)
    this.part('face',true,skin)
    if (l.style === 2) this.part('spectacles',true)
    if (!l.hat && l.style >= 4 && l.hair === new Look(l.style).hair) this.part('cut',true)
    else this.part((l.hat ? 'covered' : '')+'hair'+l.hair,true,'',false)
    if (l.hat === 1) {
      this.part('cap',true,coat)
      this.part('capBadge',true)
    } else if (l.hat === 2) this.part('hat',true)
    this.pose()
  }

  build() {
    Stack() {
      if (this.frame) {
        Image(this.frame).syncLoad(true).width('100%').height('100%').objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.Medium).id(this.portrait ? 'hiker-face' : this.thumbnail ? 'hiker-item-'+this.look.gear : 'hiker-body')
          .scale({x:this.thumbnail ? 1.1 : 1,y:this.thumbnail ? 1.1 : 1})
      } else if (this.loaded && this.scene) {
        Component3D({scene:this.scene,modelType:ModelType.TEXTURE}).width('100%').height('100%')
      } else if (this.portrait) {
        Stack({alignContent:Alignment.Top}) {
          Image(thumbnails[this.look.style]).width('160%').height('240%').objectFit(ImageFit.Fill).translate({y:'-2%'})
        }.width('100%').height('100%').clip(true)
      } else {
        Image(this.thumbnail || this.look.style === 0 ? gearPictures[this.look.gear] : thumbnails[this.look.style]).objectFit(ImageFit.Contain).width('100%').height('100%')
          .scale({x:this.thumbnail ? 1 : 0.87,y:this.thumbnail ? 1 : 0.87}).translate({y:this.thumbnail ? 0 : '4%'})
      }
    }.width('100%').height('100%')
      .onVisibleAreaChange([0,0.02],(_showing:boolean,ratio:number) => {
        this.visible = ratio>=0.02
        this.play()
      })
  }
}
