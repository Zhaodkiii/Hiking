import { util } from '@kit.ArkTS'
import { Actor } from './TrailActing'
import { image } from '@kit.ImageKit'
import { resourceManager } from '@kit.LocalizationKit'
import { Geometry, MetallicRoughnessMaterial, Node } from '@kit.ArkGraphics3D'
import { HikerMesh, loadMesh, releaseMesh, renderFrame } from './HikerBridge'

// The native fallback reads only the bundled, uncompressed, single-buffer
// GLB produced by pack-model.py. Reuse its existing accessors and materials.
interface Attributes { POSITION:number; NORMAL:number; COLOR_0:number }
interface Primitive { attributes:Attributes; indices:number }
interface Mesh { name:string; primitives:Primitive[] }
interface Accessor { count:number; bufferView:number }
interface View { byteOffset:number }
interface Document { meshes:Mesh[]; accessors:Accessor[]; bufferViews:View[] }
const STRIDE = 20

class Archive {
  model:HikerMesh
  views:Map<string, number[]> = new Map()
  constructor(bytes:Uint8Array) {
    const header = new DataView(bytes.buffer,bytes.byteOffset,bytes.length)
    if (header.getUint32(0,true)!==0x46546c67 || header.getUint32(4,true)!==2 ||
      header.getUint32(8,true)!==bytes.length || header.getUint32(16,true)!==0x4e4f534a) {
      throw new Error('无效的徒步形象模型')
    }
    const end = 20+header.getUint32(12,true)
    if (end+8>bytes.length || header.getUint32(end+4,true)!==0x004e4942) throw new Error('模型数据不完整')
    const doc = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes.slice(20,end))) as Document
    const offset = (index:number):number => end+8+doc.bufferViews[doc.accessors[index].bufferView].byteOffset
    for (const m of doc.meshes) {
      const part = m.primitives[0]
      const attr = part.attributes
      this.views.set(m.name,[offset(attr.POSITION),offset(attr.NORMAL),offset(attr.COLOR_0),offset(part.indices),
        doc.accessors[attr.POSITION].count,doc.accessors[part.indices].count])
    }
    this.model = loadMesh(bytes)
  }
}

// Both renderers receive the same per-part poses. Only visible parts are
// packed into the native job, and each submission copies under 3 KiB.
export class TrailPart {
  node?:Node
  row:Float32Array = new Float32Array(STRIDE)
  constructor(node?:Node, views?:number[]) {
    this.node = node
    if (views) this.row.set(views)
    this.row[12]=1
    this.row.fill(1,13,19)
  }
  position(x:number,y:number,z:number):void {
    if (this.node) this.node.position={x:x,y:y,z:z}
    else { this.row[6]=x; this.row[7]=y; this.row[8]=z }
  }
  rotation(x:number,y:number,z:number,w:number):void {
    if (this.node) this.node.rotation={x:x,y:y,z:z,w:w}
    else { this.row[9]=x; this.row[10]=y; this.row[11]=z; this.row[12]=w }
  }
  scale(x:number,y:number,z:number):void {
    if (this.node) this.node.scale={x:x,y:y,z:z}
    else { this.row[13]=x; this.row[14]=y; this.row[15]=z }
  }
  show(name:string,tint:string):void {
    if (this.node) this.node.visible=true
    if (tint) {
      const color=parseInt(tint.slice(1),16)
      const r = Math.pow((color>>16)/255,2.2)
      const g = Math.pow(((color>>8)&255)/255,2.2)
      const b = Math.pow((color&255)/255,2.2)
      if (this.node) {
        const mat=(this.node as Geometry).mesh.subMeshes[0].material as MetallicRoughnessMaterial
        mat.baseColor.factor={x:r,y:g,z:b,w:1}
      } else {
        this.row[16]=r
        this.row[17]=g
        this.row[18]=b
      }
    }
    this.row[19] = name==='eyes' ? 4 : name==='pupils' ? 5 : name==='face' ? 6 :
      name==='brows' ? 7 : name==='smile' ? 8 : name==='boots' || name==='rightBoot' ? 9 :
      name.endsWith('Hands') ? 1 :
      name.startsWith('hair') || name==='cut' || name.startsWith('coveredhair') ? 2 :
      name==='camera' ? 3 : 0
  }
}

let loading:Promise<Archive>|undefined = undefined
let clients:number = 0

export class TrailMesh {
  private archive?:Archive
  private held:boolean = false
  private drawing:TrailPart[] = []
  private root:TrailPart = new TrailPart()

  async open(resources:resourceManager.ResourceManager,parts:Map<string,TrailPart>):Promise<TrailPart> {
    this.held = true
    ++clients
    if (!loading) loading = resources.getRawFileContent('hiker.glb').then((bytes:Uint8Array) => new Archive(bytes))
    const model = await loading
    if (!this.held) throw new Error('形象页面已关闭')
    this.archive = model
    model.views.forEach((views:number[],name:string) => parts.set(name,new TrailPart(undefined,views)))
    return this.root
  }
  reset():void { this.drawing = [this.root] }
  show(part:TrailPart):void { this.drawing.push(part) }
  close():void {
    if (this.held && --clients===0) {
      const old = loading
      loading = undefined
      old?.then((archive:Archive) => releaseMesh(archive.model)).catch(() => {})
    }
    this.held = false
    this.archive = undefined
    this.drawing = []
  }
  // The root has no geometry. Its unused view and material fields carry
  // Swift's facial and lower-body morph weights for this actor only.
  expression(actor:Actor,style:number,rise:number):void {
    const r = this.root.row
    r[0]=style; r[1]=actor.closed; r[2]=actor.wink; r[3]=Math.max(0,-actor.shift)
    r[4]=Math.max(0,actor.shift); r[5]=actor.bend
    r[16]=actor.smile; r[17]=actor.brow; r[18]=rise
  }
  async frame(portrait:boolean,height:number):Promise<image.PixelMap> {
    if (!this.archive) throw new Error('未载入徒步形象模型')
    const width = portrait ? height : Math.floor(height*(height===560 ? 166/224 : .84))
    const packet = new Float32Array(this.drawing.length*STRIDE)
    this.root.row[19] = portrait ? 1 : 0
    this.drawing.forEach((p:TrailPart,i:number) => packet.set(p.row,i*STRIDE))
    const rgba = await renderFrame(this.archive.model,packet,width,height)
    return image.createPixelMap(rgba,{
      size:{width:width,height:height}, srcPixelFormat:image.PixelMapFormat.RGBA_8888,
      pixelFormat:image.PixelMapFormat.RGBA_8888, alphaType:image.AlphaType.PREMUL, editable:false
    })
  }
}
