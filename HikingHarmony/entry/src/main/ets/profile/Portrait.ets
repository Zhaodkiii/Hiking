import { Character, Look } from './Character'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { image } from '@kit.ImageKit'
import { common } from '@kit.AbilityKit'
import { camera, cameraPicker } from '@kit.CameraKit'
import { fileIo as fs, fileUri } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { api } from '../core/Api'
import { PINE, MUTE } from '../core/Theme'
import { digest, putSigned, Upload } from '../core/Upload'
import { Crop } from './Crop'

const ROOT = 'accounts/me/avatar/'
const SIDE = 268
interface Current { large_url?:string }
interface Operation { upload_id:string, state:string }
interface Receipt extends Operation { upload:Upload }
interface PortraitInfo {
  revision:string
  current?:Current
  can_upload:boolean
  pending?:Operation
  last_result?:Operation
}

async function selectBitmap(context:common.UIAbilityContext, capture:boolean):Promise<image.PixelMap|undefined> {
  const temp = context.cacheDir + '/portrait-' + util.generateRandomUUID() + '.jpg'
  let file:fs.File|undefined
  let src:image.ImageSource|undefined
  try {
    let uri = temp
    if (capture) {
      fs.closeSync(fs.openSync(temp,fs.OpenMode.CREATE|fs.OpenMode.READ_WRITE))
      const result = await cameraPicker.pick(context,[cameraPicker.PickerMediaType.PHOTO],{
        cameraPosition:camera.CameraPosition.CAMERA_POSITION_FRONT,saveUri:fileUri.getUriFromPath(temp)
      })
      if (result.resultCode !== 0) return undefined
    } else {
      const picker = new photoAccessHelper.PhotoViewPicker()
      const result = await picker.select({MIMEType:photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,maxSelectNumber:1})
      if (!result.photoUris.length) return undefined
      uri = result.photoUris[0]
    }
    file = fs.openSync(uri,fs.OpenMode.READ_ONLY)
    src = image.createImageSource(file.fd)
    const s = (await src.getImageInfo()).size
    const scale = Math.min(1,4096/Math.max(s.width,s.height))
    if (Math.min(s.width,s.height)*scale < 256) throw new Error('请选择清晰的照片')
    const rot = await src.getImageProperty(image.PropertyKey.ORIENTATION).catch(() => '')
    const angle = rot === 'Right-top' || rot === '6' ? 90 : rot === 'Left-bottom' || rot === '8' ? 270 :
      rot === 'Bottom-right' || rot === '3' ? 180 : 0
    return await src.createPixelMap({editable:true,rotate:angle,desiredSize:{
      width:Math.round(s.width*scale),height:Math.round(s.height*scale)}})
  } finally {
    src?.release()
    if (file) fs.closeSync(file)
    if (capture && fs.accessSync(temp)) fs.unlinkSync(temp)
  }
}

// Encode a new square JPEG. Only the rendered pixels leave the device.
async function encodeCrop(bitmap:image.PixelMap,rect:Crop):Promise<ArrayBuffer> {
  const packer = image.createImagePacker()
  try {
    await bitmap.crop({x:rect.x,y:rect.y,size:{width:rect.side,height:rect.side}})
    if (rect.output !== rect.side) await bitmap.scale(rect.output/rect.side,rect.output/rect.side)
    for (const q of [92,84,75,64]) {
      const data = await packer.packing(bitmap,{format:'image/jpeg',quality:q})
      if (data.byteLength <= 2097152) return data
    }
    throw new Error('图片过大，请尝试其他照片')
  } finally {
    packer.release()
    bitmap.release()
  }
}

@Component
export struct Portrait {
  @Link photoUrl:string
  @Prop look?:Look = undefined
  @Prop unit:number = 1
  fallback:Resource = $r('app.media.look_0')
  @State private info?:PortraitInfo = undefined
  @State private busy:boolean = false
  @State private warning:string = ''
  @State private sheet:boolean = false
  @State private mode:string = ''
  @State private bitmap?:image.PixelMap = undefined
  @State private zoom:number = 1
  @State private dx:number = 0
  @State private dy:number = 0
  private startX:number = 0
  private startY:number = 0
  private startZoom:number = 1
  private w:number = 0
  private h:number = 0
  private owner:string = api.userId

  aboutToAppear():void { this.refresh() }
  aboutToDisappear():void { this.owner = ''; this.clearImage() }
  private valid():boolean { return !!this.owner && this.owner === api.userId && !api.guest }
  private clearImage():void {
    this.bitmap?.release()
    this.bitmap = undefined
    this.mode = ''
  }

  private async refresh():Promise<void> {
    if (!this.valid()) return
    try {
      const info = JSON.parse(await api.get(ROOT)) as PortraitInfo
      if (!this.valid()) return
      this.info = info
      this.photoUrl = info.current?.large_url || ''
      this.warning = info.last_result?.state === 'rejected' ? '图片校验失败，请重新选择。' :
        info.last_result?.state === 'expired' ? '上次上传已过期，请重新选择。' : ''
    } catch (_) { this.warning = '暂时无法获取头像，请刷新重试' }
  }
  private constrain(z:number,x:number,y:number):void {
    this.zoom = Math.min(4,Math.max(1,z))
    const factor = SIDE*this.zoom/Math.min(this.w,this.h)
    const maxX = Math.max(0,(this.w*factor-SIDE)/2)
    const maxY = Math.max(0,(this.h*factor-SIDE)/2)
    this.dx = Math.max(-maxX,Math.min(maxX,x))
    this.dy = Math.max(-maxY,Math.min(maxY,y))
  }
  private async choose(capture:boolean):Promise<void> {
    if (this.busy || !this.valid()) return
    this.busy = true
    try {
      const bitmap = await selectBitmap(getContext(this) as common.UIAbilityContext,capture)
      if (!bitmap) return
      if (!this.valid() || !this.sheet) { bitmap.release(); return }
      const s = (await bitmap.getImageInfo()).size
      this.w = s.width
      this.h = s.height
      this.constrain(1,0,0)
      this.bitmap = bitmap
      this.mode = 'crop'
      this.warning = ''
    } catch (_) { this.warning = '无法读取照片，请检查权限或重新选择' }
    finally { this.busy = false }
  }

  private async change(action:string):Promise<void> {
    const state = this.info
    if (this.busy || !this.valid() || !state) return
    this.busy = true
    this.warning = ''
    try {
      if (action === 'cancel' && state.pending) {
        await api.delete(ROOT+'uploads/'+state.pending.upload_id+'/')
      } else if (action === 'remove') {
        await api.delete(ROOT,'',undefined,'"'+state.revision+'"')
      } else if (action === 'save' && this.bitmap && state.can_upload) {
        const bitmap = this.bitmap
        this.bitmap = undefined
        const rect = new Crop(this.w,this.h,this.zoom,this.dx,this.dy,SIDE)
        const bytes = await encodeCrop(bitmap,rect)
        const sha = await digest('SHA256',bytes)
        const md5 = await digest('MD5',bytes)
        let hex = ''
        for (let i=0;i<sha.length;i++) hex += sha[i].toString(16).padStart(2,'0')
        if (!this.valid()) return
        const grant = JSON.parse(await api.post(ROOT+'uploads/',JSON.stringify({
          expected_revision:state.revision,width:rect.output,height:rect.output,
          mime:'image/jpeg',byte_count:bytes.byteLength,sha256:hex,
          md5_base64:new util.Base64Helper().encodeToStringSync(md5)
        }))) as Receipt
        if (!this.valid()) return
        await putSigned(grant.upload,bytes)
        if (!this.valid()) return
        await api.post(ROOT+'uploads/'+grant.upload_id+'/complete/',JSON.stringify({uploaded:true}))
      }
      await this.refresh()
      this.sheet = false
    } catch (_) {
      await this.refresh()
      this.warning = '操作未完成，请刷新并确认当前状态。'
    } finally { this.busy = false; this.mode = '' }
  }

  @Builder
  editor() {
    Column({space:12}) {
      if (this.busy) {
        LoadingProgress().width(40).height(40)
      } else if (this.bitmap) {
        Text('调整头像').fontSize(18).fontWeight(FontWeight.Bold)
        Stack() {
          Image(this.bitmap).width(SIDE*this.w/Math.min(this.w,this.h)).height(SIDE*this.h/Math.min(this.w,this.h)).objectFit(ImageFit.Fill)
            .scale({x:this.zoom,y:this.zoom}).translate({x:this.dx,y:this.dy})
        }.width(SIDE).height(SIDE).borderRadius(SIDE/2).clip(true).backgroundColor(Color.White)
          .gesture(GestureGroup(GestureMode.Parallel,
            PanGesture().onActionStart(() => { this.startX = this.dx; this.startY = this.dy })
              .onActionUpdate((e:GestureEvent) => this.constrain(this.zoom,this.startX+e.offsetX,this.startY+e.offsetY)),
            PinchGesture().onActionStart(() => { this.startZoom = this.zoom })
              .onActionUpdate((e:GestureEvent) => this.constrain(e.scale*this.startZoom,this.dx,this.dy))))
        Slider({value:this.zoom,min:1,max:4,step:0.01}).selectedColor(PINE).accessibilityText('缩放头像')
          .onChange((z:number) => this.constrain(z,this.dx,this.dy))
        Text('重置').fontColor(PINE).onClick(() => this.constrain(1,0,0))
        Text('拖动或双指缩放来调整头像').fontSize(15)
        Text('头像会显示在个人资料、聊天和已授权的位置共享中。更换头像不会开启位置共享。').fontSize(13).fontColor(MUTE)
        Button('保存').backgroundColor(PINE).width('100%').onClick(() => this.change('save'))
      } else if (this.mode === 'remove') {
        Text('移除头像并取消正在进行的更换？')
        Button('移除头像').backgroundColor(Color.Red).onClick(() => this.change('remove'))
      } else if (this.mode === 'view') {
        Text('当前头像').fontWeight(FontWeight.Bold)
        Image(this.photoUrl).width(SIDE).height(SIDE).borderRadius(16)
      } else {
        if (this.info?.can_upload) {
          Button('从相册选择').backgroundColor(PINE).width('100%').onClick(() => this.choose(false))
          Button('拍照').backgroundColor(PINE).width('100%').onClick(() => this.choose(true))
        } else if (this.info) { Text('当前账号暂不可上传头像').fontColor(MUTE) }
        if (this.photoUrl) { Text('查看当前头像').fontColor(PINE).padding(8).onClick(() => { this.mode = 'view' }) }
        Text('刷新头像').fontColor(PINE).padding(8).onClick(() => this.refresh())
        if (this.info?.pending) {
          Text('取消本次更换').fontColor(Color.Red).padding(8).onClick(() => this.change('cancel'))
        }
        if (this.info?.current) {
          Text('移除头像').fontColor(Color.Red).padding(8).onClick(() => { this.mode = 'remove' })
        }
      }
      if (this.warning) { Text(this.warning).fontColor(MUTE).fontSize(14) }
      if (!this.busy) {
        Text(this.mode === 'view' ? '完成' : '取消').padding(10).onClick(() => { this.sheet = false })
      }
    }.width('100%').padding(18)
  }

  build() {
    Row({space:16}) {
      Column({space:5}) {
        Stack({alignContent:Alignment.Top}) {
          if (this.photoUrl) {
            Image(this.photoUrl).width('100%').height('100%').objectFit(ImageFit.Cover)
          } else if (this.look) {
            Character({look:this.look,portrait:true,yaw:0}).width('100%').height('100%')
          } else {
            Image(this.fallback).width(142).height(213).objectFit(ImageFit.Fill).translate({y:-4})
          }
        }.width(80*this.unit).height(80*this.unit).borderRadius(40*this.unit).clip(true).backgroundColor('#C5E7D7')
        Text(this.info?.current ? '更换头像' : '设置头像').fontColor(PINE).fontSize(15*this.unit).lineHeight(19*this.unit)
      }.onClick(() => { this.sheet = true }).id('avatar-edit')
        .bindSheet($$this.sheet,this.editor(),{height:SheetSize.FIT_CONTENT,onDisappear:() => this.clearImage()})
      if (this.warning) { Text(this.warning).fontColor(MUTE).fontSize(13).layoutWeight(1) }
      else if (this.info?.pending) { Text('等待上传').fontColor(MUTE).fontSize(13) }
      else if (this.info && !this.info.can_upload) { Text('当前账号暂不可上传头像').fontColor(MUTE).fontSize(13) }
    }.padding({left:20*this.unit,right:20*this.unit,top:14*this.unit,bottom:14*this.unit})
      .width('100%').backgroundColor(Color.White).borderRadius(26*this.unit)
  }
}
