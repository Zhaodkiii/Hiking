import { mountSocialBack, unmountSocialBack } from './SocialBack'
import { Community } from './Community'
import { NoticeCenter, servicePreview } from './NoticeCenter'
import { RoomPolicy } from './NoticeSettings'
import { api } from '../core/Api'
import { TrailTabs } from '../core/Theme'
import { IM, MUTED, PINE, Header, SymbolIcon, Navigate, Portrait, Thread, Threads, Services, encode, errorLabel, stamp, uuid } from './Common'
import { Live } from './Live'
import { Conversation } from './Conversation'
import { Teams } from './Teams'
import { PlanEditor } from './PlanEditor'
import { Directory } from './Directory'
import { Drafts } from './Drafts'
export { socialBack } from './SocialBack'

@Component
export struct Social {
  @Prop revision: number = 0
  @Prop route: string = ''
  @Prop targetId: string = ''
  navigate: Navigate = () => {}
  build() {
    Stack({alignContent:Alignment.Bottom}) {
      ForEach([this.route + '/' + this.targetId + '/' + this.revision], (_key: string) => {
        if ((!api.token || api.guest) && !['teams', 'team', 'findTeams', 'people', 'joinTeam'].includes(this.route)) {
          Column({space: 0}) {
            SymbolIcon({symbol:'messages',side:64,tint:'#8E8E93',pen:3.7})
            Text('登录后查看消息').fontSize(19).fontWeight(FontWeight.Bold).margin({top:16,bottom:3})
            Text('查看行程通知、同行申请和聊天消息。').fontSize(13).fontColor(MUTED)
            Button('登录').fontSize(14).padding(0).width(46).height(26).margin({top:17,bottom:9}).backgroundColor(PINE).onClick(() => this.navigate('login', ''))
            Text('寻找地点聊天室').fontSize(14).fontColor(PINE).padding(8).onClick(() => this.navigate('home', ''))
          }.width('100%').height('100%').justifyContent(FlexAlign.Center).padding({top:38})
          Text('消息').fontSize(16).fontWeight(FontWeight.Medium).position({x:'50%',y:68}).markAnchor({x:'50%'})
        } else if (this.route === 'roomPolicy') {
          RoomPolicy({roomId:this.targetId,navigate:this.navigate})
        } else if (this.route === 'noticeCenter') {
          NoticeCenter({navigate:this.navigate})
        } else if (this.route === 'chat' || this.route === 'teamChat') {
          Conversation({target:this.targetId, isTeam:this.route === 'teamChat', navigate:this.navigate})
        } else if (this.route === 'people') {
          Community({target:this.targetId,navigate:this.navigate})
        } else if (['teams', 'team', 'plans', 'findTeams', 'joinTeam'].includes(this.route)) {
          Teams({route:this.route, target:this.targetId, navigate:this.navigate})
        } else if (this.route === 'newPlan' || this.route === 'editPlan') {
          PlanEditor({target:this.targetId, editing:this.route === 'editPlan', navigate:this.navigate})
        } else if (['social', 'requests', ''].includes(this.route)) {
          Inbox({requests:this.route === 'requests', navigate:this.navigate})
        } else {
          Directory({route:this.route, target:this.targetId, navigate:this.navigate})
        }
      }, (key: string) => key)
      if (this.route === 'teams' || this.route === 'social' || this.route === '') {
        TrailTabs({selected:this.route || 'social', navigate:this.navigate})
      }
    }.width('100%').height('100%').backgroundColor(Color.White)
  }
}

@Component
struct Inbox {
  @Prop requests: boolean = false
  navigate: Navigate = () => {}
  @State rows: Thread[] = []
  @State filter: number = 0
  @State query: string = ''
  @State search: boolean = false
  @State updating: string = ''
  private inboxList: ListScroller = new ListScroller()
  @State requestCount: number = 0
  @State cursor: string = ''
  @State loading: boolean = false
  @State error: string = ''
  private live: Live = new Live()
  private drafts: Drafts = new Drafts()
  private owner: string = ''
  private labels: string[] = ['全部', '未读', '地点', '队伍', '私聊']
  private keys: string[] = ['all', 'unread', 'destination', 'team', 'direct']
  private refreshing: boolean = false

  private handleBack = (): boolean => {
    if (this.search) {
      this.search = false
      this.query = ''
    } else if (this.filter) this.filter = 0
    else return false
    return true
  }

  aboutToAppear(): void {
    mountSocialBack(this.handleBack)
    this.owner = api.userId
    this.drafts.start(this.getUIContext().getHostContext())
    this.fetch()
    this.live.open('', 0, () => this.fetch())
  }

  aboutToDisappear(): void {
    unmountSocialBack(this.handleBack)
    this.owner = ''
    this.live.close()
  }

  private async fetch(more: boolean = false): Promise<void> {
    if (this.loading) {
      this.refreshing = true
      return
    }
    this.loading = true
    try {
      const path = IM + 'inbox/?limit=50&folder=' + (this.requests ? 'requests' : 'main') +
        (more ? '&cursor=' + encodeURIComponent(this.cursor) : '')
      const page = JSON.parse(await api.get(path)) as Threads
      if (!this.owner || this.owner !== api.userId) return
      if (!this.requests) AppStorage.setOrCreate('chatBadge',Math.max(0,page.badge))
      const rows = more ? this.rows.slice() : []
      page.items.forEach((row: Thread) => {
        if (!rows.some((existing: Thread) => existing.room_id === row.room_id)) rows.push(row)
      })
      if (!more && !this.requests) {
        try {
          const extra = JSON.parse(await api.get(IM + 'inbox/services/')) as Services
          if (extra.plan) rows.push(extra.plan)
          if (extra.outing) rows.push(extra.outing)
          const center=await servicePreview(extra.plan?.unread || 0)
          if(center) rows.push(center)
        } catch (_) {
          // The ordinary room list remains usable while plan services are offline.
        }
      }
      if (!this.owner || this.owner !== api.userId) return
      this.rows = rows.sort((a: Thread, b: Thread) => Number(!!b.pinned) - Number(!!a.pinned) ||
        Date.parse(b.latest_at) - Date.parse(a.latest_at))
      this.cursor = page.next_cursor ?? ''
      this.requestCount = page.request_unread
      this.error = ''
    } catch (e) {
      this.error = errorLabel(e as Error)
    } finally {
      this.loading = false
      if (this.refreshing && this.owner) {
        this.refreshing = false
        this.fetch()
      }
    }
  }

  private closeSwipe(): void {
    try {
      this.inboxList.closeAllSwipeActions()
    } catch (_) {
      // Refresh can detach the list before the native menu callback arrives.
    }
  }

  private async update(row: Thread, key: string, value: boolean): Promise<void> {
    if (!row.room_id || this.updating || this.owner !== api.userId) return
    this.updating = row.room_id
    this.closeSwipe()
    const changes: Record<string, Object> = {'expected_revision':row.revision}
    changes[key] = value
    try {
      await api.patch(IM + 'rooms/' + row.room_id + '/me/', encode(changes), uuid())
      await this.fetch()
    } catch (e) {
      this.error = errorLabel(e as Error)
    } finally {
      this.updating = ''
    }
  }

  private askHide(row: Thread): void {
    this.closeSwipe()
    this.getUIContext().showAlertDialog({
      title:'从我的列表移出「'+row.title+'」？',
      message:row.team_ended ? '队伍已结束，移出后将无法从消息列表回看记录。' : '保留聊天记录和草稿。收到新消息后会重新出现。',
      primaryButton:{value:'取消',action:()=>{}},
      secondaryButton:{value:'确认移出',fontColor:'#FF3B30',action:()=>this.update(row,'hide',true)}
    })
  }

  @Builder
  private swipe(r:Thread) {
    Row() {
      Button(r.muted?'恢复提醒':'免打扰',{type:ButtonType.Normal}).height(81).width(82).fontSize(15)
        .backgroundColor('#FF9500').onClick(()=>this.update(r,'muted',!r.muted))
      Button('移出列表',{type:ButtonType.Normal}).height(81).width(82).fontSize(15)
        .backgroundColor('#FF3B30').onClick(()=>this.askHide(r))
    }
  }

  @Builder
  private threadMenu(r:Thread) {
    Menu() {
      MenuItem({content:r.pinned?'取消置顶':'置顶'}).onClick(()=>this.update(r,'pinned',!r.pinned))
      MenuItem({content:r.muted?'恢复提醒':'免打扰'}).onClick(()=>this.update(r,'muted',!r.muted))
      if (r.type === 'destination') {
        MenuItem({content:r.followed?'取消关注':'关注'}).onClick(()=>this.update(r,'followed',!r.followed))
      }
      MenuItem({content:'移出列表'}).onClick(()=>this.askHide(r))
    }
  }

  private preview(row: Thread): string {
    const draft = row.room_id && !row.team_ended ? this.drafts.get(row.room_id).trim() : ''
    return draft ? '[草稿] ' + draft : row.preview || '暂无消息'
  }

  private visible(): Thread[] {
    const filter = this.keys[this.filter]
    const query = this.query.trim().toLowerCase()
    return this.rows.filter((r: Thread) => (filter === 'all' || filter === r.type ||
      (filter === 'unread' && r.unread > 0)) && (!query ||
      (r.title + ' ' + this.preview(r)).toLowerCase().includes(query)))
  }

  @Builder
  private filters() {
    Menu() {
      ForEach(this.labels, (s: string, n: number) => {
        MenuItem({content: (this.filter === n ? '✓  ' : '') + s}).onClick(() => this.filter = n)
      })
    }
  }

  @Builder
  private extras() {
    Menu() {
      MenuItem({content:'寻找地点聊天室'}).onClick(() => this.navigate('home', ''))
      MenuItem({content:'通知中心'}).onClick(()=>this.navigate('noticeCenter',''))
      MenuItem({content:'推荐创作者'}).onClick(()=>this.navigate('people',''))
      MenuItem({content:'联系人'}).onClick(() => this.navigate('contacts', ''))
      MenuItem({content:'陌生人消息' + (this.requestCount ? ' · ' + this.requestCount : '')})
        .onClick(() => this.navigate('requests', ''))
      MenuItem({content:'收藏'}).onClick(() => this.navigate('savedMessages', ''))
      MenuItem({content:'定时发送'}).onClick(() => this.navigate('scheduled', ''))
      MenuItem({content:'同行邀请'}).onClick(() => this.navigate('outings', ''))
      MenuItem({content:'隐私与举报'}).onClick(() => this.navigate('privacyChat', ''))
    }
  }

  @Builder
  private inboxBar() {
    Stack() {
      Row() {
        Button({type: ButtonType.Circle}){SymbolIcon({symbol:'filter',side:23})}.backgroundColor('#FBFBFB').fontColor('#151515')
          .width(44).height(44).fontSize(20).border({width:0.5,color:'#30000000'}).accessibilityText('筛选').bindMenu(this.filters)
        Blank()
        Row() {
          Button(){SymbolIcon({symbol:'search',side:24,pen:2.3})}.backgroundColor(Color.Transparent).width(50)
            .accessibilityText('搜索会话').onClick(() => { this.search = !this.search; this.query = '' })
          Button(){SymbolIcon({symbol:'plus',side:24,pen:2.2})}.backgroundColor(Color.Transparent).width(50)
            .accessibilityText('更多操作').bindMenu(this.extras)
        }.height(44).borderRadius(22).backgroundColor('#FBFBFB').border({width:0.5,color:'#30000000'})
      }.width('100%')
      Text('消息').fontSize(16).fontWeight(FontWeight.Medium)
    }.width('100%').height(60).padding({left:14, right:14})
  }

  @Builder
  private thread(r: Thread) {
    Row({space:12}) {
      Portrait({name:r.title, diameter:46, lookIndex:r.avatar_look?.style ?? -1, kind:r.kind || r.type, url:r.avatar_url || r.cover_url || ''})
      Column({space:6}) {
        Row({space:4}) {
          Text(r.title).fontSize(16).fontWeight(FontWeight.Medium).layoutWeight(1)
            .maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
          if (r.team_ended) {
            Text('已结束').fontSize(11).fontColor(MUTED).backgroundColor('#EDEDEE')
              .padding({left:6,right:6,top:3,bottom:3}).borderRadius(10)
          }
          if (r.pinned) {
            SymbolIcon({symbol:'pin',side:15,tint:MUTED}).accessibilityText('已置顶')
          }
          Text(stamp(r.latest_at)).fontSize(12).fontColor(MUTED)
        }
        Row({space:6}) {
          Text() {
            if (!r.team_ended && r.room_id && this.drafts.get(r.room_id).trim()) {
              Span('[草稿] ').fontColor('#FF3B30')
              Span(this.drafts.get(r.room_id).trim())
            } else {
              Span(r.preview || '暂无消息')
            }
          }.maxLines(1).fontColor(MUTED).fontSize(14).layoutWeight(1)
            .textOverflow({overflow:TextOverflow.Ellipsis})
          if (r.muted) {
            SymbolIcon({symbol:'silent',side:15,tint:MUTED}).accessibilityText('免打扰')
          }
          if ((r.unread || r.pending || 0) > 0) {
            Text((r.unread || 0) > 99 ? '99+' : String(r.unread || r.pending)).height(20).fontSize(12)
              .fontColor(Color.White).backgroundColor(r.muted ? MUTED : '#FF3B30')
              .padding({left:6,right:6}).borderRadius(10).fontWeight(FontWeight.Bold)
          }
        }
      }.layoutWeight(1)
      SymbolIcon({symbol:'chevron',side:13,tint:'#B9BABD',pen:1.8})
    }.height(81).width('100%').padding({left:14,right:13}).backgroundColor(r.pinned?'#F2F2F7':Color.White)
    .onClick(() => {
      if (r.kind === 'plan') this.navigate('notices', '')
      else if (r.kind === 'center') this.navigate('noticeCenter','')
      else if (r.kind === 'outing') this.navigate('outings', '')
      else this.navigate('chat', r.room_id)
    })
    Divider().color('#E5E5E8').strokeWidth(0.6).margin({left:72,right:14})
  }

  build() {
    Column() {
      if (this.requests) {
        Header({title:'陌生人消息',back:() => this.navigate('back', '')})
      } else {
        this.inboxBar()
      }
      if (this.search) {
        Row({space:8}) {
          Search({placeholder:'搜索会话',value:this.query}).onChange((s:string) => this.query=s).layoutWeight(1)
            .defaultFocus(true)
          Button('取消').fontColor(PINE).backgroundColor(Color.Transparent).padding(6).onClick(()=>this.handleBack())
        }.width('92%')
      }
      if (this.filter > 0) {
        Text(this.labels[this.filter] + ' · ' + this.visible().length + '  ×').fontColor(PINE).padding(12)
          .onClick(() => this.filter=0)
      }
      if (this.error) {
        Text(this.error + ' · 重试').padding(12).fontColor('#C14C38').onClick(() => this.fetch())
      }
      if (!this.rows.length && this.loading) {
        LoadingProgress().width(34).height(34).margin(24)
      } else {
        Refresh({refreshing: this.loading}) {
          List({scroller:this.inboxList}) {
            ForEach(this.visible(), (r:Thread) => {
              if (r.room_id && !['center','plan','outing'].includes(r.kind || '')) {
                ListItem() { Column() { this.thread(r) } }
                  .id('messages.thread.'+r.room_id).enabled(this.updating!==r.room_id)
                  .swipeAction({end:this.swipe.bind(this,r)})
                  .bindContextMenu(this.threadMenu(r),ResponseType.LongPress)
              } else {
                ListItem() { Column() { this.thread(r) } }
              }
            }, (r:Thread) => JSON.stringify(r))
            if (!this.visible().length) {
              ListItem() {
                Column({space:16}) {
                  Text(this.query ? '未找到相关会话' : '还没有消息').fontColor(MUTED)
                  Text('发现地点聊天室').fontColor(PINE).onClick(() => this.navigate('home',''))
                }.width('100%').padding(44)
              }
            }
            if (this.cursor) {
              ListItem() { Text('加载更多会话').padding(18).fontColor(PINE).onClick(() => this.fetch(true)) }
            }
          }.width('100%').height('100%')
        }.layoutWeight(1).onRefreshing(() => this.fetch())
      }
    }.width('100%').height('100%').padding({top:48,bottom:this.requests?18:76})
  }
}
