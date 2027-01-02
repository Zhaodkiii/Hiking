import { util } from '@kit.ArkTS'
import { fileIo as fs } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { api } from '../core/Api'
import { extract, sha } from '../recording/Cloud'
import { lines } from '../recording/Shared'
import { Pin, Point, Stroke, Trail, paths, valid } from './Models'
import { displayGeometry } from './Offline'

const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
interface FileLink { size:number, sha:string, url:string }
interface Stats {
  status:string
  distance:number
  ascent:number
  altitude?:number
  seconds:number
  route:string
  reference?:string
}
interface Snapshot {
  available:boolean
  activity?:string
  summary?:Stats
  track?:FileLink
  markers?:FileLink
  updated?:number
}
export interface Marker {
  id:string
  title:string
  note:string
  lat:number
  lon:number
  photos:string[]
}
interface PhotoLink { url:string }

async function download(file:FileLink,limit:number):Promise<ArrayBuffer> {
  if (!Number.isInteger(file.size) || file.size<=0 || file.size>limit || !/^https:\/\/[^/@?#]+\//i.test(file.url)) {
    throw new Error('无效文件')
  }
  const client=http.createHttp()
  try {
    const response=await client.request(file.url,{usingCache:false,expectDataType:http.HttpDataType.ARRAY_BUFFER,
      header:{'Accept-Encoding':'identity'},maxLimit:file.size,readTimeout:15000})
    const result=response.result
    if (response.responseCode!==200 || !(result instanceof ArrayBuffer) || result.byteLength!==file.size ||
      await sha(result)!==file.sha) throw new Error('文件校验失败')
    return result
  } finally {client.destroy()}
}

export class MemberActivity {
  sid:string=''
  activity:string=''
  stats?:Stats
  updated:number=0
  markerHash:string=''
  trackHash:string=''
  markers:Marker[]=[]
  reference:Stroke[]=[]
  track:Stroke[]=[]
  failed:boolean=false

  pins():Pin[] {
    return this.markers.map((m:Marker)=>new Pin('mark:'+m.id,m.title,new Point(m.lat,m.lon),'#FF8C19'))
  }
}

// A position lease is independent of optional activity sharing. Retain display
// geometry only for this open card and check ownership after every await.
export async function snapshot(sid:string,cache:string,prior:MemberActivity,current:()=>boolean):Promise<MemberActivity> {
  const view=new MemberActivity()
  if (!current() || !UUID.test(sid)) return view
  const info=JSON.parse(await api.get('hiking/live/'+sid+'/')) as Snapshot
  if (!current() || !info.available || !info.activity || !UUID.test(info.activity) || !info.summary) return view
  view.sid=sid
  view.activity=info.activity
  view.stats=info.summary
  view.updated=info.updated || 0
  const same=prior.activity===view.activity && prior.sid===sid
  if (info.track) {
    if (same && prior.trackHash===info.track.sha) view.track=prior.track
    else {
      const data=await download(info.track,64<<20)
      if (!current()) return new MemberActivity()
      const path=cache+'/'+util.generateRandomUUID()+'.gz'
      try { view.track=lines(await extract(path,info.activity,data),'#007AFF') }
      finally { if (fs.accessSync(path)) fs.unlinkSync(path) }
    }
    view.trackHash=info.track.sha
  }
  if (current() && info.markers) {
    if (same && prior.markerHash===info.markers.sha) view.markers=prior.markers
    else {
      const data=await download(info.markers,4<<20)
      if (!current()) return new MemberActivity()
      const rows=JSON.parse(util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(data))) as Marker[]
      if (!Array.isArray(rows) || rows.length>10000 || new Set(rows.map((m:Marker)=>m.id)).size!==rows.length ||
          rows.some((m:Marker)=>!valid(m.lat,m.lon) || m.photos.length>9 || m.photos.some((id:string)=>!UUID.test(id)))) {
        throw new Error('标记无效')
      }
      view.markers=rows
    }
    view.markerHash=info.markers.sha
  }
  const version=info.summary.reference
  if (current() && version && UUID.test(version)) {
    if (same && version===prior.stats?.reference && prior.reference.length) view.reference=prior.reference
    else {
      try {
        const t=JSON.parse(await api.get('hiking/route-versions/'+version+'/')) as Trail
        if (current() && t.version_id===version && !t.demo) {
          if (t.geometry_object) t.geometry=await displayGeometry(t)
          view.reference=paths([t],true)
        }
      } catch (_) { /* an unpublished reference must not hide an authorized live track */ }
    }
  }
  return view
}

@Component
export struct MarkerImage {
  @Prop session:string=''
  @Prop photo:string=''
  @State private source:string=''
  @State private failed:boolean=false
  private visible:boolean=false
  aboutToAppear():void {this.visible=true;this.load()}
  aboutToDisappear():void {this.visible=false;this.source=''}
  private async load():Promise<void> {
    const owner=api.userId
    try {
      if (!UUID.test(this.session) || !UUID.test(this.photo)) throw new Error('无效图片')
      const link=JSON.parse(await api.get('hiking/live/'+this.session+'/photos/'+this.photo+'/')) as PhotoLink
      if (!/^https:\/\/[^/@?#]+\//i.test(link.url)) throw new Error('无效图片')
      if (this.visible && owner===api.userId) this.source=link.url
    } catch (_) { if(this.visible) this.failed=true }
  }
  build(){
    Stack(){
      if (this.failed) {Text('图片暂不可用').fontColor(Color.White)}
      else if (this.source) {
        Image(this.source).height(174).width('100%').objectFit(ImageFit.Contain).onError(()=>{this.failed=true})
      } else {LoadingProgress().width(28).height(28)}
    }.width('100%').height(174).backgroundColor(Color.Black).borderRadius(16).clip(true)
  }
}
