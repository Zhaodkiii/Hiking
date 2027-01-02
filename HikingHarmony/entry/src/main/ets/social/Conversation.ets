import { mountSocialBack, unmountSocialBack } from './SocialBack'
import { common } from '@kit.AbilityKit'
import { AttachmentSheet } from './AttachmentSheet'
import { pasteboard } from '@kit.BasicServicesKit'
import { i18n } from '@kit.LocalizationKit'
import { api } from '../core/Api'
import { IM, BLUE, MUTED, PINE, Message, Messages, Navigate, SymbolIcon, Portrait, Room, photoLayout, photoLimit, allowedMessage, draftLines, draftLength, replaceDraft, Reaction, clock, stamp,
  uuid, teamRoom, calendarDay, encode, grouped, errorLabel } from './Common'
import { VoiceDraft } from './VoiceDraft'
import { DraftEditor } from './Editor'
import { Drafts } from './Drafts'
import { Live } from './Live'
import { Photo, selectPhotos, uploadPhoto, ChatAlbum } from './Photos'

interface ReadThrough { read_through:string }
interface SavedMessage { room_id:string, message_ids:string[] }
interface HiddenMessages { message_ids:string[] }
interface BlockedAuthor { room_id:string, public_author_id:string }
interface DirectRequest { contact_token:string }
interface ScheduledText { send_at:string, time_zone:string, body:string }

interface Result {
  state: string
  message_id: string
  contact_token: string
  room_id: string
}
interface Pending {
  client: string
  body: string
}
const emoji: Record<string, string> = {'like':'👍','heart':'❤️','thanks':'🙏','laugh':'😄','check':'✅'}

@Component
export struct Conversation {
  @Prop target: string = ''
  @Prop isTeam: boolean = false
  navigate: Navigate = () => {}
  @State private room?: Room = undefined
  @State private messages: Message[] = []
  @State private cursor: string = ''
  @State private unread: string = ''
  @State private text: string = ''
  @State private error: string = ''
  @State private status: string = ''
  @State private query: string = ''
  @State private search: boolean = false
  @State private emojiPanel: boolean = false
  @State private fullDraft:boolean = false
  @State private voice:boolean = false
  private field:TextAreaController = new TextAreaController()
  private startAt:number = 0
  private endAt:number = 0
  private cursorJob:number = -1
  @State private selected: string = ''
  @State private quote?: Message = undefined
  @State private report: string = ''
  @State private reporting: boolean = false
  @State private category: string = 'spam'
  @State private sending: boolean = false
  @State private busy: boolean = false
  @State private pending?: Pending = undefined
  @State private photos: Photo[] = []
  @State private mergePhotos:boolean = true
  @State private preparing:number = 0
  @State private typing: boolean = false
  @State private attachmentsOpen: boolean = false
  @State private schedule: boolean = false
  @State private scheduledTime: number = Date.now()+3600000
  private scroller: Scroller = new Scroller()
  private owner: string = ''
  private base: string = ''
  private roomId: string = ''
  private live: Live = new Live()
  private drafts: Drafts = new Drafts()
  private pendingSync: boolean = false
  private liveRevision: number = -1
  private scrollJob: number = -1
  private stick: boolean = true
  private revoked: boolean = false

  private handleBack = (): boolean => {
    if (this.attachmentsOpen) this.showAttachments(false)
    else if (this.voice) this.voice = false
    else if (this.fullDraft) this.fullDraft = false
    else if (this.emojiPanel || this.typing) this.stopTyping()
    else if (this.reporting) this.reporting = false
    else if (this.selected) this.selected = ''
    else if (this.schedule) this.schedule = false
    else if (this.search) this.cancelSearch()
    else return false
    return true
  }

  aboutToAppear(): void {
    mountSocialBack(this.handleBack)
    this.owner = api.userId
    this.drafts.start(this.getUIContext().getHostContext())
    this.open()
  }

  aboutToDisappear(): void {
    unmountSocialBack(this.handleBack)
    this.live.close()
    clearTimeout(this.cursorJob)
    this.owner = ''
    this.clearPhotos()
    clearTimeout(this.scrollJob)
  }

  private active(): boolean {
    return !!this.owner && this.owner === api.userId && !this.revoked
  }

  private async open(): Promise<void> {
    try {
      const roomId = this.isTeam ? (await teamRoom(this.target)).room_id : this.target
      if (!this.active()) return
      this.roomId = roomId
      this.base = IM + 'rooms/' + roomId + '/'
      this.text = this.drafts.get(roomId)
      this.startAt = this.endAt = this.text.length
      const queued = this.drafts.get('pending/' + roomId)
      if (queued) this.pending = JSON.parse(queued) as Pending
      await this.load()
    } catch (e) {
      this.error = errorLabel(e as Error)
    }
  }

  private sync(revoked: boolean): void {
    if (revoked) {
      this.revoked = true
      this.fullDraft = false
      this.voice = false
      this.clearPhotos()
      this.messages = []
      this.room = undefined
      this.error = '会话访问权限已变更'
    } else if (!this.search) {
      this.load()
    }
  }

  private async load(more: boolean = false): Promise<void> {
    if (!this.active()) return
    if (this.busy) {
      this.pendingSync = true
      return
    }
    this.busy = true
    const term = this.query.trim()
    try {
      const room = JSON.parse(await api.get(this.base)) as Room
      if (!this.active()) return
      if (room.visibility_revision !== this.liveRevision) {
        this.messages = []
        this.cursor = ''
        this.unread = ''
        this.live.close()
      }
      const cursor = more ? this.cursor : ''
      const fields: Record<string, Object> = { 'q':term }
      if (cursor) fields['cursor'] = cursor
      const response = term ? await api.post(this.base + 'message-search/', encode(fields)) :
        await api.get(this.base + 'messages/?limit=30' + (cursor ? '&cursor=' + encodeURIComponent(cursor) : ''))
      const page = JSON.parse(response) as Messages
      if (!this.active() || term !== this.query.trim()) return
      if (room.visibility_revision !== page.visibility_revision) {
        this.messages = []
        this.error = '会话已更新，请重新加载'
        return
      }
      this.room = room
      const before = this.messages.length
      this.messages = more ? page.items.concat(this.messages.filter((m:Message) =>
        !page.items.some((n: Message) => m.id === n.id))) : page.items
      this.cursor = page.next_cursor ?? ''
      this.error = ''
      if (term) return
      if (!more) {
        if (!before) this.unread = page.first_unread_id || ''
        this.live.watermark = page.watermark || '0'
        const last = this.messages[this.messages.length - 1]
        if (this.stick || !before) {
          this.stick = true
          this.followBottom()
          if (last?.publish_seq && page.unread_count > 0) {
            await api.patch(this.base + 'me/', encode<ReadThrough>({read_through:last.publish_seq}), uuid())
          }
        }
      }
      if (this.active() && this.liveRevision !== room.visibility_revision) {
        this.liveRevision = room.visibility_revision
        this.live.open(this.roomId, room.visibility_revision, (revoked: boolean) => this.sync(revoked))
      }
    } catch (e) {
      this.error = errorLabel(e as Error)
      if (/REVOKED|UNAVAILABLE|FORBIDDEN|无权|权限/.test(this.error)) {
        this.room = undefined
        this.messages = []
      }
    } finally {
      this.busy = false
      if (this.pendingSync) {
        this.pendingSync = false
        this.load()
      }
    }
  }

  private can(key: string): boolean {
    return !!this.room?.capabilities.includes(key)
  }
  private cancelSearch(): void {
    this.query = ''
    this.search = false
    this.cursor = ''
    this.messages = []
    this.stick = true
    this.load()
  }

  // The page resizes with the IME. Follow the composer only when already at the
  // latest message, otherwise reading older messages must not jump to the end.
  private followBottom(): void {
    if (!this.stick || this.search || !this.messages.length) return
    clearTimeout(this.scrollJob)
    this.scrollJob = setTimeout(() => {
      if (this.active() && !this.search) this.scroller.scrollEdge(Edge.Bottom)
    }, 16)
  }

  private stopTyping():void {
    this.field.stopEditing()
    this.typing = false
    this.emojiPanel = false
  }

  private beginVoice():void {
    if (this.sending || this.pending || !this.active()) return
    this.stopTyping()
    this.voice = true
  }
  private beginEditor():void {
    if (this.sending || this.pending || !this.active()) return
    this.stopTyping()
    this.fullDraft = true
  }

  private insertAtSelection(value:string):void {
    if (this.sending || this.pending || !this.active()) return
    const at = Math.min(this.startAt,this.endAt)+value.length
    this.change(replaceDraft(this.text,this.startAt,this.endAt,value))
    this.startAt = at
    this.endAt = at
  }

  private change(s: string): void {
    if (!this.active()) return
    if (!s.length) { this.startAt=0; this.endAt=0 }
    this.text = s
    this.drafts.save(this.roomId, s)
  }

  private showAttachments(on:boolean):void{
    this.stopTyping()
    this.getUIContext().animateTo({duration:240,curve:Curve.EaseOut},()=>{this.attachmentsOpen=on})
  }
  private clearPhotos():void {
    this.photos.forEach((photo:Photo) => photo.dispose())
    this.photos = []
    this.preparing = 0
    this.mergePhotos = true
  }

  private async addPhoto(capture:boolean):Promise<void> {
    this.showAttachments(false)
    if (this.sending || this.pending || !this.active()) return
    const available = photoLimit(this.room) - this.photos.length
    if (available <= 0) { this.status = '已达到本次发送的图片数量上限'; return }
    this.sending = true
    try {
      const files = await selectPhotos(this.getUIContext().getHostContext() as common.UIAbilityContext,capture,available)
      if (!this.active()) { files.forEach((p:Photo) => p.dispose()); return }
      this.photos = this.photos.concat(files.filter((p:Photo) => !this.photos.some((v:Photo) => p.uri===v.uri)))
      this.status = ''
    } catch (_) {
      this.status = '暂时无法读取照片，请检查权限后重试'
    } finally {
      this.sending = false
    }
  }

  private async submit(): Promise<void> {
    if (!this.can('send') || this.sending || !this.active()) return
    const text = this.text.trim()
    if (!text && !this.photos.length && !this.pending) return
    if (!this.pending && this.photos.length > photoLimit(this.room)) {
      this.status = '当前会话可发送的图片数量已变更，请重新选择'
      return
    }
    if (!this.pending && !allowedMessage(text)) {
      this.status = '每条消息最多 500 个字符、8 行和 8192 字节，请精简后重试。'
      return
    }
    this.sending = true
    this.status = ''
    try {
      if (!this.pending) {
        const client = uuid()
        const fields: Record<string, Object> = {
          'client_message_id':client, 'kind':this.photos.length>1 ? 'album' : this.photos.length ? (text ? 'image_text':'image') : 'text'
        }
        if (text) fields['body'] = text
        if (this.quote) fields['reply_to_id'] = this.quote.id
        if (this.room?.type === 'destination') {
          const presence: Record<string,string> = {'identity':'unknown'}
          const omitted: Record<string,string> = {'state':'omitted'}
          fields['presence_snapshot'] = presence
          fields['location'] = omitted
        }
        if (this.photos.length) {
          for (let i=0;i<this.photos.length;i++) {
            if (!this.active()) return
            this.preparing = i+1
            await uploadPhoto(this.base,this.owner,this.photos[i])
          }
          if (!this.active()) return
          this.preparing = 0
          if (this.photos.length>1) fields['presentation'] = photoLayout(this.photos.length,this.mergePhotos)
          fields['media_ids'] = this.photos.map((p:Photo) => p.mediaId)
          fields['upload_generations'] = this.photos.map((p:Photo) => p.generation)
        }
        this.pending = {client:client,body:encode(fields)}
        this.drafts.save('pending/' + this.roomId, JSON.stringify(this.pending))
      }
      const receipt = JSON.parse(await api.post(this.base + 'messages/', this.pending.body, this.pending.client)) as Result
      this.drafts.save('pending/' + this.roomId, '')
      if (!this.active()) return
      this.pending = undefined
      this.clearPhotos()
      this.quote = undefined
      this.change('')
      this.emojiPanel = false
      this.status = receipt.state === 'pending' ? '图片审核中' : ''
      this.stick = true
      await this.load()
    } catch (e) {
      this.error = errorLabel(e as Error)
    } finally {
      this.preparing = 0
      this.sending = false
    }
  }

  private async perform(m: Message, action: string): Promise<void> {
    const path = this.base + 'messages/' + m.id + '/'
    this.selected = ''
    try {
      if (action === 'reply') {
        this.schedule=false
        this.quote = m
        return
      } else if (action === 'copy') {
        await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, m.body || ''))
        this.status = '已复制'
        return
      } else if (action === 'save') {
        await api.post(IM + 'me/saved/', encode<SavedMessage>({room_id:this.roomId,message_ids:[m.id]}), uuid())
        this.status = '已收藏'
      } else if (action === 'hide') {
        await api.post(this.base + 'hidden/', encode<HiddenMessages>({message_ids:[m.id]}), uuid())
      } else if (action === 'remove') {
        await api.delete(path, '', uuid())
      } else if (action === 'block' && m.author) {
        await api.post(IM + 'me/blocks/', encode<BlockedAuthor>({room_id:this.roomId,public_author_id:m.author.id}), uuid())
      } else if (action === 'direct' && m.author) {
        const card = JSON.parse(await api.get(this.base + 'authors/' + m.author.id + '/card/')) as Result
        if (!this.active()) return
        const target = JSON.parse(await api.post(IM + 'direct/', encode<DirectRequest>({contact_token:card.contact_token}), uuid())) as Result
        this.navigate('chat', target.room_id)
        return
      } else if (action === 'report') {
        const key = uuid()
        const fields: Record<string,Object> = {'client_request_id':key,'category':this.category}
        if (this.report.trim()) fields['detail'] = this.report.trim()
        await api.post(path + 'reports/', encode(fields), key)
        this.reporting = false
        this.report = ''
        this.status = '举报已提交'
      } else if (emoji[action]) {
        const url = path + 'reactions/' + action + '/'
        if (m.reactions?.some(r => r.key === action && r.mine)) await api.delete(url, '', uuid())
        else await api.put(url, '{}', uuid())
      }
      this.load()
    } catch (e) {
      this.error = errorLabel(e as Error)
    }
  }

  private confirm(m: Message, key: string, label: string): void {
    this.getUIContext().showAlertDialog({title:label,message:m.body || '确认操作？',
      primaryButton:{value:'取消',action:()=>{}},
      secondaryButton:{value:'确认',action:()=>this.perform(m,key)}})
  }

  private timeLabel(s: string): string {
    const d = new Date(s)
    const day = stamp(s)
    return (day === clock(d) ? '今天' : day) + ' ' + clock(d)
  }

  @Builder
  private actions(m: Message) {
    Column({space:10}) {
      if (this.can('react')) {
        Row({space:20}) {
          ForEach(Object.keys(emoji), (k:string) => {
            Text(emoji[k]).fontSize(23).onClick(() => this.perform(m,k))
          })
        }
      }
      Row({space:12}) {
        if (this.can('send')) {
          Text('回复').fontColor(BLUE).onClick(() => this.perform(m,'reply'))
        }
        if (m.body) {
          Text('复制').fontColor(BLUE).onClick(() => this.perform(m,'copy'))
        }
        Text('收藏').fontColor(BLUE).onClick(() => this.perform(m,'save'))
        Text('隐藏').fontColor(BLUE).onClick(() => this.confirm(m,'hide','仅对我隐藏'))
        if (m.mine) {
          Text('撤回').fontColor('#CC4039').onClick(() => this.confirm(m,'remove','撤回消息'))
        } else if (m.author) {
          if (this.room?.type !== 'direct') {
            Text('私聊').fontColor(BLUE).onClick(() => this.perform(m,'direct'))
          }
          Text('屏蔽').fontColor('#CC4039').onClick(() => this.confirm(m,'block','屏蔽用户'))
          Text('举报').fontColor('#CC4039').onClick(() => this.reporting = !this.reporting)
        }
      }
      if (this.reporting) {
        Row({space:12}) {
          ForEach(['spam','abuse','privacy','other'], (key:string, i:number) => {
            Text(['广告','骚扰','隐私','其他'][i]).fontColor(this.category === key ? PINE : MUTED)
              .onClick(() => this.category = key)
          })
        }
        TextInput({placeholder:'补充说明（选填）',text:this.report}).maxLength(1000).onChange((s:string)=>this.report=s)
        Button('提交举报').backgroundColor(PINE).onClick(()=>this.perform(m,'report'))
      }
    }.width('100%').padding(12).backgroundColor('#F2F2F7').borderRadius(16)
  }

  @Builder
  private bubble(m: Message, same: boolean) {
    Row({space:8}) {
      if (!m.mine) {
        if (same) {
          Blank().width(34)
        } else {
          Portrait({name:m.author?.name || '徒友',url:m.author?.avatar_url || '',diameter:34,kind:'direct',lookIndex:m.author?.avatar_look?.style ?? -1})
        }
      }
      Column({space:4}) {
        if (!m.mine && !same && this.room?.type !== 'direct') {
          Text(m.author?.name || '徒友').fontColor(MUTED).fontSize(13)
        }
        Column({space:4}) {
          if (m.reply_to) {
            Text(m.reply_to.excerpt || '引用内容不可用').maxLines(2).fontSize(13)
              .fontColor(m.mine ? '#CCFFFFFF' : MUTED)
          }
          if (m.attachments?.length) {
            ChatAlbum({roomId:m.room_id,messageId:m.id,items:m.attachments,presentation:m.presentation||''})
          }
          if (m.pin) {
            Text('⌖  ' + m.pin.label).fontColor(m.mine ? Color.White : PINE)
          }
          if(m.resource){
            Text(m.resource.title||m.resource.name||'分享已失效').fontColor(m.mine?Color.White:PINE)
              .fontWeight(FontWeight.Bold).onClick(()=>{
                const item=m.resource
                if(item?.destination_id)this.navigate('place',item.destination_id)
                else if(item?.route_id)this.navigate('route',item.route_id)
                else if(item?.plan_id)this.navigate('team',item.plan_id)
              })
          }
          if(m.card){Text(m.card.summary).fontWeight(FontWeight.Bold).fontColor(m.mine?Color.White:PINE)}
          if (m.body || (!m.attachments?.length && !m.pin && !m.resource && !m.card)) {
            Text(m.body || '内容已不可用').fontColor(m.mine ? Color.White : '#152E25').fontSize(16).lineHeight(20)
          }
        }.padding(m.attachments?.length && !m.body && !m.reply_to && !m.pin && !m.card && !m.resource ?
          0 : {left:13,right:13,top:9,bottom:9}).borderRadius(20)
        .backgroundColor(m.mine ? BLUE : '#F2F2F7')
        .onClick(() => {this.selected='';this.stopTyping()})
        .gesture(LongPressGesture().onAction(() => {
          this.selected=this.selected === m.id ? '' : m.id
          this.reporting=false
        }))
        if (m.reactions?.length) {
          Row({space:8}) {
            ForEach(m.reactions, (r:Reaction) => {
              Text((emoji[r.key] || r.key) + ' ' + r.count).fontSize(13).fontColor(r.mine ? BLUE : MUTED)
                .onClick(()=>{if (this.can('react')) this.perform(m,r.key)})
            })
          }
        }
      }.constraintSize({maxWidth:'77%'}).alignItems(m.mine ? HorizontalAlign.End : HorizontalAlign.Start)
    }.width('100%').alignItems(VerticalAlign.Top).justifyContent(m.mine ? FlexAlign.End : FlexAlign.Start)
    .margin({top:same ? 4 : 11})
    if (this.selected === m.id) {
      this.actions(m)
    }
  }

  @Builder
  private conversationMenu() {
    Menu() {
      MenuItem({content:'查找聊天记录'}).onClick(() => {
        this.stopTyping()
        this.search = true
      })
      if (this.room) {
        MenuItem({content:'消息通知'}).onClick(()=>this.navigate('roomPolicy',this.roomId+':'+(this.room?.type||'')))
      }
      MenuItem({content:'我的收藏'}).onClick(()=>this.navigate('savedMessages',''))
      if (this.room?.team) {
        MenuItem({content:'队伍详情'}).onClick(()=>this.navigate('team',this.room?.team?.plan_id || ''))
      }
      if (this.room?.destination_id) {
        MenuItem({content:'现场地图'}).onClick(()=>this.navigate('live',this.room?.destination_id||''))
      }
      if (this.can('send') && !this.pending && !this.sending) {
        MenuItem({content:'展开编辑'}).onClick(()=>this.beginEditor())
        if(this.room?.actions?.includes('schedule') && !this.quote && !this.photos.length) {
          MenuItem({content:'定时发送'}).onClick(()=>{
            this.stopTyping()
            this.schedule = true
            this.scheduledTime = Date.now()+3600000
          })
        }
      }
      MenuItem({content:'定时列表'}).onClick(()=>this.navigate('scheduled',''))
    }
  }

  @Builder
  private top() {
    Row() {
      Button({type:ButtonType.Circle}){SymbolIcon({symbol:'back',pen:2.4})}.width(42).height(42).fontSize(28).fontColor(Color.Black).accessibilityText('返回')
        .border({width:0.5,color:'#30000000'}).backgroundColor('#55FFFFFF').onClick(()=>this.navigate('back',''))
      Row({space:8}) {
        if (this.room?.peer?.author) {
          Portrait({name:this.room?.peer?.author?.name || '',url:this.room?.peer?.author?.avatar_url || '',diameter:32,kind:'direct',lookIndex:this.room?.peer?.author?.avatar_look?.style ?? -1})
        }
        Column() {
          Text(this.room?.title || '').fontSize(16).fontWeight(FontWeight.Bold).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
          Text(this.room?.type === 'direct' ? '私聊' : this.room?.type === 'team' ? '队伍群聊' : '地点群聊')
            .fontColor(MUTED).fontSize(12)
        }
      }.layoutWeight(1).justifyContent(FlexAlign.Center).onClick(() => {
        if (this.room?.team) this.navigate('team',this.room.team.plan_id)
      })
      Button({type:ButtonType.Circle}){SymbolIcon({symbol:'more',pen:3,side:21})}.width(42).height(42)
        .border({width:0.5,color:'#30000000'}).backgroundColor('#55FFFFFF')
        .id('chat.more').accessibilityText('更多操作').bindMenu(this.conversationMenu)
    }.height(60).width('100%').padding({left:14,right:14})
    if (this.search) {
      Row() {
        TextInput({placeholder:'搜索消息',text:this.query}).layoutWeight(1).backgroundColor(Color.White)
          .enterKeyType(EnterKeyType.Search).defaultFocus(true).id('chat.search')
          .onChange((s:string)=>this.query=s).onSubmit(()=>{this.cursor='';this.load()})
        Text('取消').padding(12).fontColor(BLUE).onClick(()=>{this.cancelSearch()})
      }.padding(10)
    }
  }

  private async scheduleMessage():Promise<void>{
    const minutes=(this.scheduledTime-Date.now())/60000
    if(minutes<1||minutes>43200) {
      this.error='请选择未来一分钟至三十天内的时间'
      return
    }
    if(this.sending||!this.active()||this.photos.length||this.pending||this.quote||!this.text.trim())return
    if(!allowedMessage(this.text.trim())){ this.status='每条消息最多 500 个字符、8 行和 8192 字节，请精简后重试。'; return }
    this.sending=true
    try{
      await api.post(this.base+'scheduled/',encode<ScheduledText>({send_at:new Date(this.scheduledTime).toISOString(),
        time_zone:i18n.getTimeZone().getID(),body:this.text.trim()}))
      this.change('')
      this.schedule=false
      this.status='已定时发送'
      this.error=''
    }catch(e){
      this.error=errorLabel(e as Error)
    }finally{
      this.sending=false
    }
  }

  @Builder
  private scheduleEditor(){
    Column({space:12}){
      Row({space:15}){
        Text('发送时间').layoutWeight(1)
        Text(calendarDay(new Date(this.scheduledTime))).fontColor(BLUE).onClick(()=>{
          this.getUIContext().showDatePickerDialog({selected:new Date(this.scheduledTime),start:new Date(),
            end:new Date(Date.now()+2592000000),onAccept:(v:DatePickerResult)=>{
              const date=new Date(this.scheduledTime)
              date.setFullYear(v.year!,v.month!,v.day!)
              this.scheduledTime=date.getTime()
            }})
        })
        Text(clock(new Date(this.scheduledTime))).fontColor(BLUE).onClick(()=>{
          this.getUIContext().showTimePickerDialog({selected:new Date(this.scheduledTime),useMilitaryTime:true,
            onAccept:(v:TimePickerResult)=>{
              const date=new Date(this.scheduledTime)
              date.setHours(v.hour!,v.minute!,0,0)
              this.scheduledTime=date.getTime()
            }})
        })
      }
      Row({space:16}){
        Text('取消').fontColor(MUTED).onClick(()=>this.schedule=false)
        Button('确认定时发送').backgroundColor(BLUE).enabled(!!this.text.trim()&&!this.sending)
          .onClick(()=>this.scheduleMessage())
      }
    }.padding(14).backgroundColor(Color.White).borderRadius(22)
  }

  @Builder
  private tools() {
    Menu() {
      MenuItem({content:'语音转文字'}).onClick(() => this.beginVoice())
      MenuItem({content:'展开编辑'}).onClick(() => this.beginEditor())
      if (this.room?.actions?.includes('schedule') && !this.pending && !this.quote && !this.photos.length) {
        MenuItem({content:'定时发送'}).onClick(() => {
          this.stopTyping()
          this.schedule = true
          this.scheduledTime = Date.now()+3600000
        })
      }
    }
  }
  @Builder
  private voiceSheet() {
    VoiceDraft({dismiss:() => { this.voice=false },accept:(s:string) => {
      if (this.active() && this.voice) this.insertAtSelection(s)
      this.voice=false
    }})
  }
  @Builder
  private editor() {
    DraftEditor({value:this.text,start:this.startAt,end:this.endAt,close:() => { this.fullDraft = false },
      update:(value:string,start:number,end:number) => {
        this.startAt = start
        this.endAt = end
        if (this.text !== value) this.change(value)
      }})
  }

  @Builder
  private composer() {
    if (this.schedule) {
      this.scheduleEditor()
    }
    if (this.quote) {
      Text((this.quote?.body || '[引用消息]')+'  ×').maxLines(1).fontColor(MUTED)
        .padding(8).enabled(!this.pending && !this.sending).onClick(()=>{this.quote=undefined})
    }
    if (this.photos.length) {
      Row() {
        Text(this.preparing ? '准备照片 '+this.preparing+'/'+this.photos.length : '已选 '+this.photos.length+' 张')
          .fontColor(MUTED).layoutWeight(1).fontSize(14)
        if (this.photos.length>1) {
          Text('合并为图组').fontSize(14)
          Toggle({type:ToggleType.Switch,isOn:this.mergePhotos}).selectedColor(BLUE)
            .onChange((value:boolean) => this.mergePhotos = value)
        }
      }.padding({left:16,right:16,top:8,bottom:4}).enabled(!this.sending && !this.pending)
      Scroll() {
        Row({space:8}) {
          ForEach(this.photos,(photo:Photo) => {
            Stack({alignContent:Alignment.TopEnd}) {
              Image(photo.uri).width(76).height(76).objectFit(ImageFit.Cover).borderRadius(9)
              Button('×',{type:ButtonType.Circle}).fontSize(17).width(24).height(24).backgroundColor('#95000000')
                .margin(3).accessibilityText('移除照片').onClick(() => {
                  this.photos = this.photos.filter((item:Photo) => item.key !== photo.key)
                  photo.dispose()
                })
            }
          },(photo:Photo) => photo.key)
        }.padding({left:14,right:14})
      }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off).enabled(!this.sending && !this.pending)
    }
    if (this.pending && !this.sending) {
      Row({space:22}) {
        Text('上次发送未确认，点击重试').fontColor(BLUE).onClick(()=>this.submit())
        Text('放弃重试').fontColor(MUTED).onClick(()=>{
          this.drafts.save('pending/'+this.roomId,'')
          this.pending = undefined
          this.clearPhotos()
        })
      }.padding(9)
    }
    Row({space:8}) {
      Button({type:ButtonType.Circle}){SymbolIcon({symbol:'plus',side:21,tint:BLUE})}.fontColor(BLUE).width(46).height(46).fontSize(23)
        .backgroundColor('#FAFAFD').border({width:0.5,color:'#28000000'}).id('chat.attach')
        .enabled(!this.schedule&&!this.pending&&!this.sending&&(this.can('image')||!!this.room?.actions?.includes('resource')||!!this.room?.actions?.includes('forward')))
        .onClick(()=>this.showAttachments(true)).accessibilityText('添加图片或位置')
        .bindContextMenu(this.tools(),ResponseType.LongPress)
      Row() {
        TextArea({text:this.text,controller:this.field,placeholder:this.room?.type==='team' ? '发到 '+this.room.title+'…' : '说点什么…'})
          .fontSize(16).placeholderColor('#B8B8BF').backgroundColor(Color.Transparent).caretColor(BLUE).id('chat.composer')
          .onEditChange((editing:boolean)=>{this.typing=editing})
          .layoutWeight(1).maxLines(3).padding({left:16,right:4,top:11,bottom:11})
          .onTextSelectionChange((start:number,end:number) => { this.startAt=start; this.endAt=end })
          .onFocus(() => { this.emojiPanel=false; this.followBottom() })
          .onChange((s:string)=>this.change(s)).enabled(!this.sending && !this.pending)
        Stack(){SymbolIcon({symbol:'smile',side:28})}.height(44).width(42).accessibilityText('表情')
          .enabled(!this.pending&&!this.sending).onClick(()=>{
            this.field.stopEditing()
            this.getUIContext().animateTo({duration:180,curve:Curve.EaseOut},() => { this.emojiPanel=!this.emojiPanel })
          })
        if (this.sending) {
          LoadingProgress().width(33).height(33)
        } else if (!this.schedule && (this.text.trim() || this.photos.length || this.pending)) {
          Button('↑',{type:ButtonType.Circle}).fontSize(24).backgroundColor(BLUE).height(34).width(34)
            .margin({right:6}).onClick(()=>this.submit()).id('chat.send').accessibilityText('发送')
        } else {
          Stack(){SymbolIcon({symbol:'mic',side:27,pen:1.7})}.width(36).height(44).margin({right:6})
            .onClick(()=>this.beginVoice()).accessibilityText('语音转文字').id('chat.voice')
        }
      }.constraintSize({minHeight:46,maxHeight:96}).layoutWeight(1).borderRadius(23).backgroundColor('#F1F1F6').border({width:0.5,color:'#13000000'})
        .bindSheet($$this.voice,this.voiceSheet(),{height:SheetSize.MEDIUM,detents:[SheetSize.MEDIUM,SheetSize.LARGE]})
    }.padding({left:13,right:13,top:7,bottom:8}).alignItems(VerticalAlign.Bottom)
      .bindSheet($$this.fullDraft,this.editor(),{height:SheetSize.LARGE,onDisappear:() => {
        if (!this.active()) return
        clearTimeout(this.cursorJob)
        this.cursorJob = setTimeout(() => {
          if (!this.active()) return
          this.getUIContext().getFocusController().requestFocus('chat.composer')
          this.field.setTextSelection(this.startAt,this.endAt)
        },80)
      }})
    if (draftLines(this.text)>8 || draftLength(this.text)>500) {
      Text(draftLines(this.text)+'/8 行　'+draftLength(this.text)+'/500').fontColor('#C24930').fontSize(13)
    }
    if (this.emojiPanel) {
      Row({space:16}) {
        ForEach(['👍','❤️','🙏','😄','✅','🏔️','🥾'],(v:string)=>{
          Text(v).fontSize(24).onClick(()=>this.insertAtSelection(v))
        })
      }.padding(16)
    }
  }

  build() {
    Stack({alignContent:Alignment.Bottom}) {
    Column() {
      this.top()
      if (this.error) {
        Text(this.error + (this.revoked ? '' : ' · 重新加载')).fontColor('#C24930').padding(10)
          .onClick(()=>{ if (!this.revoked) { if(this.base) this.load(); else this.open() } })
      }
      List({scroller:this.scroller}) {
        if (this.cursor) {
          ListItem() {
            Text('加载更早消息').fontColor(BLUE).padding(14).onClick(()=>this.load(true))
          }
        }
        ForEach(this.messages,(m:Message,i:number)=>{
          ListItem() {
            Column() {
              if (!i || Date.parse(m.published_at)-Date.parse(this.messages[i-1].published_at)>300000) {
                Text(this.timeLabel(m.published_at)).fontSize(12).fontColor('#809488').padding({top:13})
              }
              if (m.id === this.unread && !this.search) {
                Text('以下是新消息').fontColor(BLUE).fontSize(12).padding(6)
              }
              if (['system','withdrawn','revoked'].includes(m.kind)) {
                Text(m.body || '消息已撤回').fontColor(MUTED).fontSize(13).padding(10)
              } else {
                this.bubble(m,i>0 && grouped(this.messages[i-1],m,this.unread))
              }
            }.width('100%')
          }
        },(m:Message,i:number)=>i+'-'+JSON.stringify(m))
      }.width('100%').layoutWeight(1).backgroundColor(Color.White).padding({left:14,right:14,bottom:12})
      .id('chat.timeline').scrollBar(BarState.Auto).edgeEffect(EdgeEffect.Spring)
      .onSizeChange(() => this.followBottom())
      .onTouch((e:TouchEvent) => {
        if (e.type === TouchType.Move) {
          clearTimeout(this.scrollJob)
          if (this.typing && !this.search) this.stopTyping()
        }
      })
      .onScrollIndex((_first:number,last:number)=>this.stick=last>=this.messages.length-1+(this.cursor?1:0))
      .onClick(() => {this.selected='';this.stopTyping()})
      if (this.status) {
        Text(this.status).fontColor(MUTED).padding(8).onClick(()=>this.status='')
      }
      if (!this.search && this.can('send')) {
        this.composer()
      } else if (this.room && !this.search) {
        Text(this.can('muted') ? '当前已被禁言' : '当前会话不可发送消息').fontColor(MUTED).padding(14)
      }
    }.width('100%').height('100%').backgroundColor('#F2F2F7').padding({top:48,bottom:this.typing || this.search ? 0 : 29})
      if(this.attachmentsOpen&&this.room){
        AttachmentSheet({room:this.room,dismiss:()=>this.showAttachments(false),
          sent:()=>{this.showAttachments(false);this.stick=true;this.load()},pick:(camera:boolean)=>this.addPhoto(camera)})
      }
    }.width('100%').height('100%')
  }
}
