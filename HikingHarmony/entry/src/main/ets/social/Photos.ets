import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { image } from '@kit.ImageKit'
import { common } from '@kit.AbilityKit'
import { camera, cameraPicker } from '@kit.CameraKit'
import { fileIo as fs, fileUri } from '@kit.CoreFileKit'
import { digest, putSigned, Upload } from '../core/Upload'
import { util } from '@kit.ArkTS'
import { api } from '../core/Api'
import { IM, MUTED, encode, uuid, Attachment, Message, Messages } from './Common'

interface ImageAllocation { client_media_id:string, bytes:number, mime:string, width:number, height:number, source:string, quality:string, sha256:string, content_md5:string }

interface Grant {
  media_id:string
  generation:number
  upload:Upload
}
interface Access {
  available:boolean
  url:string
  media_id:string
  variant:string
  resource_rev?:number
}

export class Photo {
  uri:string
  capturePath:string
  key:string = uuid()
  mediaId:string = ''
  generation:number = 0
  constructor(uri:string,capturePath:string='') {
    this.uri = uri
    this.capturePath = capturePath
  }
  dispose():void {
    // Only files created for this camera capture belong to this client.
    if (!this.capturePath) return
    try {
      if (fs.accessSync(this.capturePath)) fs.unlinkSync(this.capturePath)
    } catch (_) { /* The sandbox may have purged the camera cache. */ }
  }
}

// Keep selected files private until the user presses send.
export async function selectPhotos(context:common.UIAbilityContext,capture:boolean,limit:number):Promise<Photo[]> {
  if (limit < 1) return []
  if (capture) {
    const path = context.cacheDir+'/chat-'+uuid()+'.jpg'
    const photo = new Photo(fileUri.getUriFromPath(path),path)
    let accepted = false
    try {
      fs.closeSync(fs.openSync(path,fs.OpenMode.CREATE|fs.OpenMode.READ_WRITE))
      const result = await cameraPicker.pick(context,[cameraPicker.PickerMediaType.PHOTO],{
        cameraPosition:camera.CameraPosition.CAMERA_POSITION_BACK,saveUri:photo.uri
      })
      accepted = result.resultCode === 0 && fs.statSync(path).size > 0
      return accepted ? [photo] : []
    } finally {
      if (!accepted) photo.dispose()
    }
  }
  const picker = new photoAccessHelper.PhotoViewPicker()
  const selection = await picker.select({MIMEType:photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,maxSelectNumber:limit})
  return selection.photoUris.slice(0,limit).map((uri:string) => new Photo(uri))
}

// Decode and re-encode pixels to remove EXIF, GPS and filenames. Upload sequentially so
// a nine-image album never holds nine decoded full-size photos in memory.
export async function uploadPhoto(base:string,owner:string,photo:Photo):Promise<void>{
  if (photo.mediaId) return
  const uri = photo.capturePath || photo.uri
  const origin = photo.capturePath ? 'camera' : 'album'
  const f = fs.openSync(uri,fs.OpenMode.READ_ONLY)
  let bitmap: image.PixelMap | undefined
  let source: image.ImageSource | undefined
  const packer = image.createImagePacker()
  let payload = new ArrayBuffer(0)
  let width = 0
  let height = 0
  try {
    source = image.createImageSource(f.fd)
    const size = (await source.getImageInfo()).size
    const factor = Math.min(1,2048 / Math.max(size.width,size.height))
    const orientation = await source.getImageProperty(image.PropertyKey.ORIENTATION).catch(() => '')
    const angle = orientation === 'Right-top' || orientation === '6' ? 90 : orientation === 'Left-bottom' ||
      orientation === '8' ? 270 : orientation === 'Bottom-right' || orientation === '3' ? 180 : 0
    bitmap = await source.createPixelMap({rotate:angle,desiredSize:{width:Math.max(1,Math.round(size.width*factor)),
      height:Math.max(1,Math.round(size.height*factor))}})
    const output = (await bitmap.getImageInfo()).size
    width = output.width
    height = output.height
    payload = await packer.packing(bitmap,{format:'image/jpeg',quality:86})
  } finally {
    bitmap?.release()
    source?.release()
    packer.release()
    fs.closeSync(f)
  }
  if (!payload.byteLength || payload.byteLength > 8388608) throw new Error('图片过大，请重新选择')
  const key = photo.key
  const sha = await digest('SHA256',payload)
  const md5 = await digest('MD5',payload)
  let hex = ''
  for (let i = 0; i < sha.length; i++) hex += sha[i].toString(16).padStart(2,'0')
  if (!owner || owner !== api.userId) throw new Error('当前账号已变更')
  const grant = JSON.parse(await api.post(base+'media/',encode<ImageAllocation>({client_media_id:key,bytes:payload.byteLength,
    mime:'image/jpeg',width:width,height:height,source:origin,quality:'standard',sha256:hex,
    content_md5:new util.Base64Helper().encodeToStringSync(md5)}), key)) as Grant
  const up = grant.upload
  if (owner !== api.userId) {
    throw new Error('上传授权失效，请重新选择')
  }
  await putSigned(up,payload)
  photo.mediaId = grant.media_id
  photo.generation = grant.generation
}

@Component
export struct ChatPicture {
  @Prop mediaId:string = ''
  @Prop side:number = 0
  @State link:string = ''
  @State problem:boolean = false
  @State large:boolean = false
  @State display:string = ''
  @State displayError:boolean = false
  private owner:string = ''
  private revision:number = 0

  aboutToAppear():void {
    this.owner = api.userId
    this.fetch(false)
  }
  aboutToDisappear():void { this.owner = ''; this.revision++ }

  private async fetch(full:boolean):Promise<void> {
    const rev = this.revision
    try {
      const url = await mediaLink(this.mediaId, full ? 'display' : 'thumb',false)
      if (!this.owner || this.owner !== api.userId || rev !== this.revision) return
      if (full) this.display = url
      else this.link = url
      this.problem = false
    } catch (_) {
      if (full) this.displayError = true
      else this.problem = true
    }
  }

  @Builder
  viewer() {
    Stack() {
      if (this.displayError) {
        Text('图片不可用，轻点重试').fontColor(Color.White).onClick(() => { this.displayError = false; this.fetch(true) })
      } else if (this.display) {
        Image(this.display).objectFit(ImageFit.Contain).width('100%').height('100%').onError(() => this.displayError = true)
      } else { LoadingProgress().color(Color.White).width(42).height(42) }
      Button('×',{type:ButtonType.Circle}).fontSize(28).backgroundColor('#60000000').width(44).height(44)
        .position({x:16,y:60}).onClick(() => this.large = false).accessibilityText('关闭')
    }.width('100%').height('100%').backgroundColor(Color.Black)
  }

  build() {
    Stack() {
      if (this.link && !this.problem) {
        Image(this.link).width('100%').height('100%').objectFit(ImageFit.Cover)
          .onClick(() => { this.large=true; this.displayError=false; this.fetch(true) }).onError(() => this.problem=true)
      } else if (this.problem) {
        Text('重试').fontColor(MUTED).padding(8).onClick(() => this.fetch(false))
      } else { LoadingProgress().width(26).height(26) }
    }.width(this.side || 162).height(this.side || 148).borderRadius(7).clip(true).backgroundColor('#F4F4F7')
      .bindContentCover($$this.large,this.viewer(),{onDisappear:() => { this.display=''; this.revision++ }})
  }
}

async function mediaLink(id:string,variant:string,reveal:boolean):Promise<string> {
  if (!id) throw new Error('图片不可用')
  const fields:Record<string,Object> = {'variant':variant}
  if (reveal) fields['reveal'] = true
  const result = JSON.parse(await api.post(IM+'media/'+id+'/access/',encode(fields))) as Access
  if (!result.available || result.media_id !== id || result.variant !== variant || !result.url.startsWith('https://')) {
    throw new Error('图片不可用')
  }
  return result.url
}

@Component
export struct ChatAlbum {
  @Prop roomId:string = ''
  @Prop messageId:string = ''
  @Prop items:Attachment[] = []
  @Prop presentation:string = ''
  @State expanded:boolean = false
  @State revealed:boolean = false
  @State private ephemeral:string = ''
  @State private failed:boolean = false
  private generation:number = 0
  aboutToDisappear():void { this.clearReveal() }

  private clearReveal():void {
    this.generation++
    this.ephemeral = ''
    this.failed = false
  }
  // A folded attachment has no media_id. Resolve it only in response to a tap,
  // scoped to this viewer, and never write its URL into history or draft storage.
  private async reveal():Promise<void> {
    this.clearReveal()
    const generation = this.generation
    const owner = api.userId
    try {
      const context = JSON.parse(await api.get(IM+'rooms/'+this.roomId+'/messages/'+this.messageId+
        '/context/?reveal=true&before=0&after=0')) as Messages
      if (generation !== this.generation || owner !== api.userId) return
      const message = context.items.find((m:Message) => m.id === this.messageId && m.room_id === this.roomId)
      const item = message?.attachments?.[0]
      if (!item || item.visibility !== 'visible') throw new Error('图片不可用')
      const url = await mediaLink(item.media_id,'display',true)
      if (generation === this.generation && owner === api.userId) this.ephemeral = url
    } catch (_) { if (generation === this.generation) this.failed = true }
  }

  @Builder
  stranger() {
    Stack() {
      if (this.failed) { Text('图片不可用，轻点重试').fontColor(Color.White).onClick(() => this.reveal()) }
      else if (this.ephemeral) {
        Image(this.ephemeral).width('100%').height('100%').objectFit(ImageFit.Contain).onError(() => this.failed = true)
      } else { LoadingProgress().width(42).height(42).color(Color.White) }
      Button('×',{type:ButtonType.Circle}).fontSize(28).backgroundColor('#60000000').width(44).height(44)
        .position({x:16,y:60}).onClick(() => { this.clearReveal(); this.revealed = false }).accessibilityText('关闭')
    }.width('100%').height('100%').backgroundColor(Color.Black)
  }

  build() {
    if (this.items.some((item:Attachment) => item.visibility === 'folded')) {
      Text('查看陌生人图片').padding(12).fontColor('#007AFF').onClick(() => { this.revealed = true; this.reveal() })
        .bindContentCover($$this.revealed,this.stranger(),{onDisappear:() => this.clearReveal()})
    } else if (this.presentation === 'stack' && this.items.length > 2 && !this.expanded) {
      Stack({alignContent:Alignment.BottomEnd}) {
        ForEach([2,1,0],(index:number) => {
          ChatPicture({mediaId:this.items[index].media_id,side:154})
            .border({width:2,color:Color.White}).borderRadius(7).translate({x:index*6,y:-index*6})
        })
        Text(this.items.length+' 张').fontSize(13).fontColor(Color.White).fontWeight(FontWeight.Bold)
          .backgroundColor('#99000000').padding(10).borderRadius(20).margin(7).onClick(() => this.expanded = true)
      }.margin({top:12,right:12})
    } else if (this.items.length > 1 && this.presentation !== 'rows') {
      Column({space:4}) {
        Flex({wrap:FlexWrap.Wrap}) {
          ForEach(this.items,(item:Attachment) => {
            ChatPicture({mediaId:item.media_id,side:this.items.length<=4 ? 98 : 65}).margin(1)
          },(item:Attachment) => item.media_id)
        }.width(this.items.length<=4 ? 200 : 201)
        if (this.expanded) { Text('收起图组').fontSize(13).padding(5).onClick(() => this.expanded = false) }
      }
    } else {
      Column({space:3}) {
        ForEach(this.items,(item:Attachment) => {
          ChatPicture({mediaId:item.media_id})
        },(item:Attachment) => item.media_id)
      }
    }
  }
}
