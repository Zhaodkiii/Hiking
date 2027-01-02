import { common } from '@kit.AbilityKit'
import { api } from '../core/Api'
import { IM, PINE, Room, SymbolIcon, allowedMessage, encode, errorLabel, photoLimit, uuid } from '../social/Common'
import { Drafts } from '../social/Drafts'
import { Photo, selectPhotos, uploadPhoto } from '../social/Photos'

export interface MapRoom extends Room {
  state:string
  team_ended?:boolean
}

interface Pending {
  client:string
  body:string
}
interface Receipt { state:string }
interface Payload { kind:string, client_message_id:string }

function restriction(room:MapRoom):string {
  if (room.team_ended) return '队伍已结束，仅可查看聊天记录'
  if (room.state === 'archived') return '会话已归档，仅可查看聊天记录'
  if (room.state === 'closed' || room.state === 'read_only') return '当前会话只读'
  if (room.capabilities.includes('muted')) return '你已被禁言，暂时无法发送消息'
  return room.state === 'open' && room.capabilities.includes('send') ? '' : '当前会话暂不可发送'
}

@Component
export struct MapComposer {
  @Prop room:MapRoom
  @Prop compact:boolean=false
  @Prop @Watch('dismissRequested') dismissRequest:number = 0
  @Prop comments:boolean = true
  @Prop unread:number = 0
  toggle:() => void = () => {}
  open:() => void = () => {}
  close:() => void = () => {}
  sent:() => void = () => {}
  picking:(active:boolean) => void = () => {}
  @State private value:string = ''
  @State private pending?:Pending = undefined
  @State private photo?:Photo = undefined
  @State private busy:boolean = false
  @State private external:boolean = false
  private drafts:Drafts = new Drafts()
  private owner:string = ''
  private channel:string = ''
  private focusJob:number = -1

  aboutToAppear():void {
    this.owner = api.userId
    this.channel = this.room.room_id
    this.drafts.start(this.getUIContext().getHostContext())
    this.value = this.drafts.get(this.channel)
    const raw = this.drafts.get('pending/'+this.channel)
    if (raw) {
      // Only replay a request generated here. Rich chat replies and albums
      // must be reviewed in the original editor before a retry.
      this.external = true
      try {
        const queued = JSON.parse(raw) as Pending
        if (queued.client && this.drafts.get('map-client/'+this.channel) === queued.client) {
          this.pending = queued
          this.external = false
        }
      } catch (_) {}
    }
    this.focus()
  }
  aboutToDisappear():void {
    clearTimeout(this.focusJob)
    this.owner = ''
    this.photo?.dispose()
  }
  private active():boolean {
    return !!this.owner && this.owner === api.userId && !!api.token && !api.guest &&
      this.channel === this.room.room_id && ['team','destination'].includes(this.room.type)
  }
  private focus():void {
    clearTimeout(this.focusJob)
    this.focusJob = setTimeout(() => {
      if (this.active() && !this.pending && !this.external && !restriction(this.room)) {
        this.getUIContext().getFocusController().requestFocus('chat.composer')
      }
    },100)
  }
  private notify(message:string):void {
    if (!this.active()) return
    try { this.getUIContext().getPromptAction().showToast({message:message}) } catch (_) {}
  }
  private async pick(capture:boolean):Promise<void> {
    if (this.busy || this.pending || !this.active() || restriction(this.room) || !photoLimit(this.room)) return
    this.busy = true
    this.picking(true)
    try {
      const files = await selectPhotos(this.getUIContext().getHostContext() as common.UIAbilityContext,capture,1)
      if (!this.active()) {
        files.forEach((p:Photo) => p.dispose())
        return
      }
      if (files.length) {
        this.photo?.dispose()
        this.photo = files[0]
      }
    } catch (_) {
      this.notify('暂时无法读取照片，请检查权限后重试')
    } finally {
      this.picking(false)
      if (this.active()) {
        this.busy = false
        this.focus()
      }
    }
  }
  private dismissRequested():void {
    this.dismiss(this.close)
  }
  private dismiss(next:() => void):void {
    if (this.busy) return
    if (this.photo && !this.pending) {
      this.getUIContext().showAlertDialog({title:'取消发图？',message:'已输入的文字将保留在此频道。',
        primaryButton:{value:'留下',action:() => {}},
        secondaryButton:{value:'取消发图',action:() => { if (this.active()) next() }}})
    } else next()
  }

  private async send():Promise<void> {
    if (this.busy || this.external || !this.active() || restriction(this.room)) return
    const text = this.value.trim()
    if (!this.pending && !text && !this.photo) return
    if (!this.pending && !allowedMessage(text)) {
      this.notify('每条消息最多 500 个字符、8 行和 8192 字节，请精简后重试。')
      return
    }
    const base = IM+'rooms/'+this.channel+'/'
    const key = 'pending/'+this.channel
    this.busy = true
    try {
      const latest = JSON.parse(await api.get(base)) as MapRoom
      if (!this.active()) return
      if (latest.room_id !== this.channel || latest.type !== this.room.type ||
        latest.visibility_revision !== this.room.visibility_revision) throw new Error('会话权限已变更，请重新进入')
      if (restriction(latest)) throw new Error(restriction(latest))
      if (!this.pending) {
        const client = uuid()
        const fields:Record<string,Object> = {'client_message_id':client,
          'kind':this.photo ? (text ? 'image_text' : 'image') : 'text'}
        if (text) fields['body'] = text
        if (latest.type === 'destination') {
          const presence:Record<string,string> = {'identity':'unknown'}
          const location:Record<string,string> = {'state':'omitted'}
          fields['presence_snapshot'] = presence
          fields['location'] = location
        }
        if (this.photo) {
          if (!photoLimit(latest)) throw new Error('当前频道暂不可发送图片')
          await uploadPhoto(base,this.owner,this.photo)
          if (!this.active() || !this.photo || restriction(this.room) || !photoLimit(this.room)) return
          fields['media_ids'] = [this.photo.mediaId]
          fields['upload_generations'] = [this.photo.generation]
        }
        if (this.drafts.get(key)) throw new Error('有未确认消息，请打开群聊查看')
        this.pending = {client:client,body:encode(fields)}
        this.drafts.save('map-client/'+this.channel,client)
        this.drafts.save(key,JSON.stringify(this.pending))
      }
      const payload = JSON.parse(this.pending.body) as Payload
      if (payload.client_message_id !== this.pending.client) throw new Error('消息已变更，请打开群聊查看')
      if (payload.kind !== 'text' && !photoLimit(latest)) throw new Error('当前频道暂不可发送图片')
      const encoded = JSON.stringify(this.pending)
      const receipt = JSON.parse(await api.post(base+'messages/',this.pending.body,this.pending.client)) as Receipt
      if (this.drafts.get(key) === encoded) {
        this.drafts.save(key,'')
        this.drafts.save('map-client/'+this.channel,'')
        if (this.drafts.get(this.channel) === this.value) this.drafts.save(this.channel,'')
      }
      if (!this.active()) return
      if (receipt.state === 'pending') this.notify('图片审核中')
      this.sent()
    } catch (e) {
      this.notify(errorLabel(e as Error))
    } finally {
      if (this.active()) this.busy = false
    }
  }

  build() {
    Column({space:8}) {
      if (!this.compact) {
      Row({space:8}) {
        Text('发到 '+this.room.title).fontSize(13).fontWeight(FontWeight.Bold).layoutWeight(1)
          .maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis}).fontColor('#132C20')
        Button('弹',{type:ButtonType.Circle}).width(46).height(46).fontSize(20).fontWeight(FontWeight.Bold)
          .fontColor(this.comments ? '#045E2E' : '#777777').backgroundColor(this.comments ? '#26045E2E' : Color.Transparent)
          .onClick(this.toggle).id('chat.toggleComments').accessibilityText(this.comments ? '隐藏弹幕' : '显示弹幕')
        Stack({alignContent:Alignment.TopEnd}) {
          Button({type:ButtonType.Circle}) {
            SymbolIcon({symbol:'chat',side:22})
          }.width(46).height(46).backgroundColor('#B8FFFFFF').id('chat.toggleMap').accessibilityText('打开群聊')
            .onClick(() => this.dismiss(this.open))
          if (this.unread > 0) {
            Text(this.unread > 99 ? '99+' : String(this.unread)).fontSize(11).fontColor(Color.White)
              .backgroundColor('#FF3B30').borderRadius(11).height(20).constraintSize({minWidth:20})
              .padding({left:5,right:5}).textAlign(TextAlign.Center).offset({x:4,y:-4}).hitTestBehavior(HitTestMode.None)
          }
        }
      }.width('100%').padding({left:14}).backgroundBlurStyle(BlurStyle.Regular)
        .backgroundColor('#DDFFFFFF').borderRadius(23)
      }
      if (this.photo && !this.pending) {
        Stack({alignContent:Alignment.TopEnd}) {
          Image(this.photo.uri).width(72).height(54).objectFit(ImageFit.Cover).borderRadius(9)
          Button('×',{type:ButtonType.Circle}).fontSize(16).width(24).height(24).backgroundColor('#99000000')
            .enabled(!this.busy).onClick(() => { this.photo?.dispose(); this.photo = undefined }).accessibilityText('移除照片')
        }
      }
      Row({space:8}) {
        if (this.external || restriction(this.room)) {
          Text(this.external ? '上次发送未确认，打开群聊查看' : restriction(this.room)).fontSize(14)
            .layoutWeight(1).onClick(() => this.dismiss(this.open)).padding(12).backgroundColor('#F0FFFFFF').borderRadius(23)
        } else {
          if (photoLimit(this.room) && !this.pending) {
            Button({type:ButtonType.Circle}) {
              SymbolIcon({symbol:'plus',side:22,tint:PINE})
            }.width(46).height(46).backgroundColor('#EEFFFFFF').id('chat.attach').accessibilityText('选照片或拍照')
              .enabled(!this.busy).bindMenu([{value:'相册',action:() => this.pick(false)},{value:'拍照',action:() => this.pick(true)}])
          }
          if (this.pending) {
            Text(this.busy ? '正在发送…' : '发送未确认，点此重试').fontSize(14).layoutWeight(1).fontColor(PINE)
              .padding(12).backgroundColor('#F0FFFFFF').borderRadius(23).onClick(() => this.send())
          } else {
            TextArea({text:this.value,placeholder:'发到'+this.room.title+'…'})
              .fontSize(17).maxLines(3).padding({left:16,right:6,top:12,bottom:12}).caretColor(PINE)
              .backgroundColor('#F0FFFCF4').borderRadius(23).layoutWeight(1).constraintSize({minHeight:46,maxHeight:88})
              .id('chat.composer').accessibilityText('发消息').enabled(!this.busy)
              .onChange((s:string) => {
                if (this.active() && !this.busy) { this.value = s; this.drafts.save(this.channel,s) }
              })
          }
        }
        if (!this.compact || !!this.photo || !!this.pending || this.external) {
        Button('⌄',{type:ButtonType.Circle}).fontSize(24).fontColor(PINE).width(44).height(44)
          .backgroundColor('#E8FFFFFF').id('chat.dismissKeyboard').accessibilityText('收起键盘')
          .onClick(() => this.dismiss(this.close))
        }
        if (this.busy) {
          LoadingProgress().width(44).height(44)
        } else if (!this.external && !restriction(this.room) && !this.pending) {
          Button(this.photo ? '发送' : '↑').fontSize(this.photo ? 16 : 24).height(46).width(this.photo ? 64 : 46)
            .padding(0).fontColor(Color.White).backgroundColor(PINE).enabled(!!this.value.trim() || !!this.photo)
            .id('chat.send').accessibilityText('发送').onClick(() => this.send())
        }
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
