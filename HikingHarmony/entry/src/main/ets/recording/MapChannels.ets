import { MapComposer, MapRoom } from './MapComposer'
import { ChatPicture } from '../social/Photos'
import { api } from '../core/Api'
import { Page, Place } from '../explore/Models'
import { IM, PINE, Navigate, Threads, Thread, Team, Message, Messages, Portrait, SymbolIcon, teamRoom } from '../social/Common'
import { Live } from '../social/Live'

interface Channel {
  room_id:string
  type:string
  title:string
  unread:number
}

// Previewing is read-only. Sending requires an explicit user action. Do not join presence, share coordinates or advance read-through.
@Component
export struct MapChannels {
  navigate:Navigate = () => {}
  @Prop @Watch('reload') destinationId:string = ''
  @Prop @Watch('reload') teamId:string = ''
  @StorageProp('hikingForeground') @Watch('activity') foreground:boolean = true
  @Prop dismissRequest:number = 0
  @Prop @Watch('beginInput') inputRequest:number = 0
  onEditing:(active:boolean) => void = () => {}
  @State private editing:boolean = false
  @State private room?:MapRoom = undefined
  @State private comments:boolean = true
  @State private unread:number = 0
  private pickerOpen:boolean = false
  private feed:Scroller = new Scroller()
  private scrollJob:number = -1
  @Prop space:number = 0
  @Prop suspended:boolean = false
  @State private expanded:boolean = false
  @State private latestRows:Message[] = []
  @State private channels:Channel[] = []
  @State private current?:Channel = undefined
  @State private comment?:Message = undefined
  private live:Live = new Live()
  private epoch:number = 0
  private request:number = 0
  private owner:string = ''
  private listener:string = ''
  private latest:string = ''
  private hide:number = -1
  private previous:string = ''

  aboutToAppear():void { this.reload() }
  aboutToDisappear():void { this.stop() }

  private activity():void {
    if (!this.pickerOpen) {
      this.reload()
      return
    }
    // The system photo picker temporarily backgrounds the app.
    if (!this.foreground) {
      this.request++
      this.live.close()
      this.listener = ''
      this.latestRows = []
      this.comment = undefined
      clearTimeout(this.hide)
    } else if (this.current && this.valid(this.epoch)) this.preview(this.current,this.epoch)
  }
  private finishPicker(active:boolean):void {
    this.pickerOpen = active
    if (!active && !this.foreground) this.reload()
  }
  private beginInput():void {
    if (!this.valid(this.epoch)) {
      this.navigate('login','')
      return
    }
    if (!this.room || !this.current) {
      try {
        this.getUIContext().getPromptAction().showToast({message:this.current ? '正在连接频道' : '请先选择地点或队伍'})
      } catch (_) {}
      return
    }
    if (this.editing) return
    this.editing = true
    this.onEditing(true)
    this.showLatest()
  }
  private endInput():void {
    if (!this.editing) return
    this.editing = false
    this.onEditing(false)
  }
  private showLatest():void {
    clearTimeout(this.scrollJob)
    if (!this.expanded && !this.editing) return
    this.scrollJob = setTimeout(() => {
      if (this.comments && !this.suspended && this.latestRows.length && (this.expanded || this.editing) &&
        this.space >= (this.editing ? 214 : 140)) {
        this.feed.scrollEdge(Edge.Bottom)
      }
    },80)
  }
  private sentMessage():void {
    this.endInput()
    if (this.current && this.valid(this.epoch)) this.preview(this.current,this.epoch)
  }
  private stop():void {
    this.endInput()
    clearTimeout(this.scrollJob)
    this.latestRows = []
    this.room = undefined
    this.pickerOpen = false
    this.request++
    this.epoch++
    this.live.close()
    this.listener = ''
    this.latest = ''
    clearTimeout(this.hide)
    this.comment = undefined
    this.current = undefined
    this.unread = 0
    this.channels = []
  }
  private valid(key:number):boolean {
    return key === this.epoch && this.foreground && this.owner === api.userId && !!api.token && !api.guest
  }
  private reload():void {
    this.stop()
    if (this.owner !== api.userId) this.previous = ''
    this.owner = api.userId
    if (this.valid(this.epoch)) this.load(this.epoch)
  }
  private async load(key:number):Promise<void> {
    let rows:Channel[] = []
    try {
      const inbox = JSON.parse(await api.get(IM+'inbox/?limit=50&folder=main')) as Threads
      inbox.items.forEach((r:Thread) => {
        if (r.type === 'destination' || r.type === 'team') {
          rows.push({type:r.type,room_id:r.room_id,title:r.title,unread:r.unread})
        }
      })
    } catch (_) {}
    if (!this.valid(key)) return
    this.channels = rows.slice()
    // Active teams can have no message history yet.
    try {
      const directory = JSON.parse(await api.get(IM+'plan-live/')) as Page<Team>
      if (!this.valid(key)) return
      directory.items.forEach((team:Team) => {
        if (team.room_id && !rows.some((r:Channel) => r.room_id === team.room_id)) {
          rows.push({type:'team',room_id:team.room_id,title:team.title,unread:0})
        }
      })
      this.channels = rows.slice()
    } catch (_) {}
    if (!this.valid(key)) return
    let preferred = ''
    try {
      let ids = this.destinationId
      if (!ids) {
        const list = JSON.parse(await api.get('hiking/destinations/?limit=20')) as Page<Place>
        if (!this.valid(key)) return
        ids = list.items.map((p:Place) => p.id).join(',')
      }
      if (ids) {
        const places = JSON.parse(await api.get('hiking/spatial-catalog/?destinations='+ids)) as Page<Place>
        if (!this.valid(key)) return
        places.items.forEach((p:Place) => {
          const id = p.room_id
          if (!id) return
          if (p.id === this.destinationId) preferred = id
          if (!rows.some((r:Channel) => r.room_id === id)) {
            rows.push({type:'destination',room_id:id,title:p.name,unread:0})
          }
        })
      }
    } catch (_) {}
    if (!this.valid(key)) return
    if (this.teamId) {
      try {
        const team = await teamRoom(this.teamId)
        preferred = team.room_id
        if (!rows.some((r:Channel) => r.room_id === team.room_id)) {
          rows.push({type:'team',room_id:team.room_id,title:team.title,unread:0})
        }
      } catch (_) {}
    }
    if (!this.valid(key)) return
    this.channels = rows
    const recent = rows.find((r:Channel) => r.room_id === (preferred || this.previous))
    if (!this.current && recent) this.selectRoom(recent)
  }
  private selectRoom(row?:Channel):void {
    this.endInput()
    this.room = undefined
    clearTimeout(this.scrollJob)
    this.request++
    this.live.close()
    clearTimeout(this.hide)
    this.comment = undefined
    this.latestRows = []
    this.expanded = false
    this.unread = 0
    this.listener = ''
    this.latest = ''
    this.current = row
    this.previous = row?.room_id || ''
    if (row && this.valid(this.epoch)) this.preview(row,this.epoch)
  }
  private async preview(row:Channel,key:number):Promise<void> {
    const serial = ++this.request
    const path = IM+'rooms/'+row.room_id+'/'
    try {
      const room = JSON.parse(await api.get(path)) as MapRoom
      if (!this.valid(key) || serial !== this.request) return
      if (room.type !== row.type || room.room_id !== row.room_id) throw new Error('会话已变更')
      const page = JSON.parse(await api.get(path+'messages/?limit=30')) as Messages
      if (!this.valid(key) || serial !== this.request) return
      if (room.visibility_revision !== page.visibility_revision) throw new Error('会话权限已更新')
      this.room = room
      this.unread = page.unread_count || 0
      const visible = page.items.filter((m:Message) => m.room_id === row.room_id &&
        !['withdrawn','revoked','system'].includes(m.kind))
      this.latestRows = visible
      if (this.latest !== visible[visible.length-1]?.id) this.showLatest()
      this.displayLatest(visible[visible.length-1])
      this.live.watermark = page.watermark || '0'
      const tag = row.room_id + '/' + room.visibility_revision
      if (this.listener !== tag) {
        this.listener = tag
        this.live.open(row.room_id,room.visibility_revision,(revoked:boolean) => {
          if (!this.valid(key) || this.listener !== tag) return
          if (revoked) {
            this.selectRoom()
            this.reload()
          } else this.preview(row,key)
        })
      }
    } catch (_) {
      if (this.valid(key) && serial === this.request) {
        this.selectRoom()
        try { this.getUIContext().getPromptAction().showToast({message:'现场连接已中断，重新进入'}) } catch (_) {}
      }
    }
  }
  private displayLatest(m?:Message):void {
    if (m && m.id === this.latest) return
    this.latest = m?.id || ''
    clearTimeout(this.hide)
    this.getUIContext().animateTo({duration:200,curve:Curve.EaseOut},() => { this.comment = m })
    if (m) this.hide = setTimeout(() => {
      this.getUIContext().animateTo({duration:200,curve:Curve.EaseOut},() => { this.comment = undefined })
    },5000)
  }
  private openChat():void {
    if (this.current && this.valid(this.epoch)) {
      this.endInput()
      this.navigate('chat',this.current.room_id)
    }
    else this.reload()
  }
  private choices(type:string):MenuElement[] {
    if (!api.token || api.guest) return [{value:'登录后查看',action:() => this.navigate('login','')}]
    const items:MenuElement[] = []
    this.channels.filter((r:Channel) => r.type === type).forEach((r:Channel) => {
      items.push({value:(r.room_id === this.current?.room_id ? '✓ ' : '')+r.title+
        (r.unread ? ' ('+r.unread+')' : ''),action:() => this.selectRoom(r)})
    })
    if (this.current?.type === type) {
      items.push({value:'发消息',action:() => this.beginInput()})
      items.push({value:this.comments ? '隐藏弹幕' : '显示弹幕',action:() => { this.comments = !this.comments }})
      items.push({value:this.expanded ? '仅显示最新消息' : '展开消息', action:() => { this.expanded = !this.expanded; this.comments = true; this.showLatest() }})
      items.push({value:'进入聊天',action:() => this.openChat()})
      items.push({value:'关闭频道',action:() => this.selectRoom()})
    }
    if (type === 'team') items.push({value:'加入队伍',action:() => this.navigate('joinTeam','')})
    items.push({value:'刷新频道',action:() => this.reload()})
    return items
  }
  private dot(type:string):boolean {
    return this.channels.some((r:Channel) => r.type === type && r.room_id !== this.current?.room_id && r.unread > 0)
  }
  private caption(m:Message):string {
    if (m.presentation === 'folded' || m.attachments?.[0]?.visibility === 'folded') return '[已折叠图片]'
    return m.body || m.pin?.label || m.resource?.title || m.resource?.name || m.card?.summary ||
      (m.attachments?.length ? '[图片]' : '[消息]')
  }

  @Builder
  private channelButton(type:string,label:string) {
    Stack({alignContent:Alignment.TopEnd}) {
      Button({type:ButtonType.Circle}) {
        if (type === 'destination') {
          Stack() {
            Row().width(21).height(21).borderRadius(11).border({color:PINE,width:1.6})
              .backgroundColor(this.current?.type === type ? PINE : Color.Transparent)
            SymbolIcon({symbol:'pin',side:18,tint:this.current?.type === type ? '#FFFFFF' : PINE})
          }
        } else {
          Row({space:-6}) {
            SymbolIcon({symbol:'person',side:19,tint:PINE,pen:this.current?.type === type ? 3 : 2})
            SymbolIcon({symbol:'person',side:17,tint:PINE,pen:this.current?.type === type ? 3 : 2})
          }
        }
      }.width(44).height(44).backgroundColor('#75FFFFFF').backgroundBlurStyle(BlurStyle.Thin)
        .border({width:0.6,color:'#42000000'})
        .accessibilityText(label+(this.current?.type === type ? this.current.title : ''))
        .id(type === 'team' ? 'recording.channel.teamMenu' : 'recording.channel.placeMenu')
        .enabled(!this.editing).bindMenu(this.choices(type))
      if (this.dot(type)) {
        Row().width(8).height(8).borderRadius(5).backgroundColor('#FF9500').margin(3).hitTestBehavior(HitTestMode.None)
      }
    }
  }
  @Builder
  private bubble(m:Message) {
    Row({space:5}) {
      Portrait({name:m.author?.name || '徒步者',url:m.author?.avatar_url || '',diameter:20,
        lookIndex:m.author?.avatar_look?.style ?? -1})
      Text() {
        Span((m.mine ? '我' : m.author?.name || '徒步者')+(m.identity === 'offsite' ? ' · 场外' : ''))
          .fontWeight(FontWeight.Medium).fontColor('#94FABD')
        Span(m.attachments?.[0]?.visibility === 'visible' && !m.body ? '' : '：'+this.caption(m))
      }.fontSize(15).fontColor('#FFFFFF').maxLines(2).textOverflow({overflow:TextOverflow.Ellipsis}).flexShrink(1)
      if (m.presentation !== 'folded' && m.attachments?.[0]?.visibility === 'visible' && m.attachments[0].media_id) {
        ChatPicture({mediaId:m.attachments[0].media_id,side:56})
      }
    }.constraintSize({maxWidth:290}).padding({left:9,right:11,top:6,bottom:6}).borderRadius(17)
      .backgroundColor('#C7131313').onClick(() => {
        if (this.editing) return
        if (this.expanded) this.openChat()
        else { this.expanded = true; this.showLatest() }
      }).id('recording.channel.preview')
      .transition(TransitionEffect.translate({y:-10}).combine(TransitionEffect.OPACITY))
  }
  build() {
    Column({space:4}) {
      Row({space:6}) {
        this.channelButton('destination','地点')
        this.channelButton('team','队伍')
      }.width('100%').padding({left:52,right:52}).justifyContent(FlexAlign.End)
        .hitTestBehavior(HitTestMode.Transparent)
      Column() {
        if (this.comments && !this.suspended && this.space >= (this.editing ? 180 : 140)) {
          if (this.expanded || this.editing) {
            Scroll(this.feed) {
              Column({space:4}) {
                ForEach(this.latestRows, (item:Message) => {
                  this.bubble(item)
                }, (item:Message) => JSON.stringify(item))
              }.alignItems(HorizontalAlign.Start)
            }.constraintSize({maxHeight:Math.max(0,this.space - (this.editing ? 214 : 36))})
              .scrollBar(BarState.Off).clip(true)
          } else if (this.comment) {
            ForEach([this.comment], (item:Message) => {
              this.bubble(item)
            }, (item:Message) => JSON.stringify(item))
          }
        }
      }.alignItems(HorizontalAlign.Start).padding({top:this.editing ? 0 : 32})
        .hitTestBehavior(HitTestMode.Transparent)
      if (this.editing && this.room) {
        Blank().layoutWeight(1).hitTestBehavior(HitTestMode.None)
        MapComposer({room:this.room,dismissRequest:this.dismissRequest,comments:this.comments,unread:this.unread,
          toggle:() => { this.comments = !this.comments; this.showLatest() },
          open:() => this.openChat(), close:() => this.endInput(),
          sent:() => this.sentMessage(),picking:(active:boolean) => this.finishPicker(active)})
      }
    }.width('100%').height(this.editing ? Math.max(164,this.space+44) : 'auto')
      .alignItems(HorizontalAlign.Start).hitTestBehavior(HitTestMode.Transparent)
  }
}
