import { retryPending } from '../recording/Cloud'
import { profileScale } from './ProfileMetrics'
import { Portrait } from './Portrait'
import { Annual, yearSummary, Trend } from './Annual'
import { RecentHike } from './Recent'
import { Glyph } from '../recording/Shared'
import { RecommendedHikers } from '../social/Community'
import { LineIcon } from '../core/LineIcon'
import { common } from '@kit.AbilityKit'
import { api } from '../core/Api'
import { PINE, MUTE, INK, Navigate, NavTitle, TrailTabs } from '../core/Theme'
import { Look, Character, normalized } from './Character'
import { readLook, hasPendingLook } from './Wardrobe'
import { Hike, session } from '../recording/Session'

interface Member {
  verified?:boolean
  public_id:string
  nickname: string
  bio: string
  is_public: boolean
  avatar_url?: string
  avatar_look?: Look
}
interface Medal { slot:number, title:string, threshold:number, enabled:boolean }
interface Snapshot {
  visible?:boolean
  medals?: Medal[]
  profile: Member
  annual: Annual
  following_count: number
  follower_count: number
}

@Component
export struct Profile {
  navigate: Navigate = () => {}
  @Prop route: string = 'profile'
  @State nickname: string = ''
  @State bio: string = ''
  @State publicPage: boolean = false
  @State profileImage: string = ''
  @State look: Look = new Look()
  @State monthly: boolean = false
  @State awards: boolean = false
  @State following: number = 0
  @State fans: number = 0
  @State count: number = 0
  @State up: number = 0
  @State hours: number = 0
  @State km: number = 0
  @State months: number[] = []
  @State recent: Hike[] = []
  @State hint: string = ''
  @State loaded: boolean = false
  @State verified:boolean = false
  @State hidden:boolean = false
  @State publicId:string = ''
  @State busy: boolean = false
  @State private editing:boolean = false
  @State private draftName:string = ''
  @State private draftBio:string = ''
  @State private draftPublic:boolean = false
  @State private editError:string = ''
  @State private refreshing:boolean = false
  @State private pending:number = 0
  @State private syncFailed:boolean = false
  private owner:string = api.userId
  private disposed:boolean = false
  private request:number = 0
  private annualSnapshot?:Annual
  @State private editorHeight:number = 750
  @State private headerScale:number = 1
  @State angle: number = -13.178
  private originYaw: number = 0
  private formal: boolean = !!api.userId && !api.guest
  @State medalsList: Medal[] = [
    {slot:0,title:'初上山野',threshold:1,enabled:true},
    {slot:1,title:'百里足迹',threshold:100,enabled:true},
    {slot:2,title:'云端行者',threshold:10000,enabled:true}
  ]
  private targets:string[] = ['完成徒步','累计公里','爬升米数']
  private listScroller:Scroller = new Scroller()

  aboutToAppear():void {
    this.disposed = false
    session.attach(getContext(this) as common.UIAbilityContext)
    this.look = readLook(getContext(this))
    this.recent = session.history().filter((h:Hike) => !h.imported)
    this.load()
  }

  aboutToDisappear():void { this.disposed = true; this.request++ }

  private valid():boolean {
    return !this.disposed && this.owner===api.userId
  }

  private async refresh():Promise<void> {
    if (this.refreshing || this.editing || !this.valid()) return
    this.refreshing = true
    this.syncFailed = false
    try {
      if (this.formal && session.sync.since) {
        try { await retryPending(getContext(this).cacheDir) }
        catch (_) { if (this.valid()) this.syncFailed = true }
      }
      if (!this.valid()) return
      this.recent = session.history().filter((h:Hike) => !h.imported)
      await this.load()
    } finally { if (this.valid()) this.refreshing = false }
  }

  private async load():Promise<void> {
    if (!this.valid()) return
    const seq = ++this.request
    const since = session.sync.since
    this.pending = this.formal && since ? this.recent.filter((h:Hike) =>
      h.owner===this.owner && h.start>=since && (!h.cloudRevision || h.reviewPending)).length : 0
    this.hint = ''
    if (this.formal) {
      try {
        const result = JSON.parse(await api.get('hiking/me/profile/')) as Snapshot
        if (!this.valid() || seq!==this.request) return
        const p = result.profile
        if (result.medals) this.medalsList = result.medals.filter((m:Medal) => m.enabled && m.slot >= 0 && m.slot < 3 && m.threshold > 0)
        this.verified = !!p.verified
        this.hidden = result.visible === false && p.is_public
        this.publicId = p.public_id
        this.nickname = p.nickname ?? ''
        this.bio = p.bio ?? ''
        this.publicPage = p.is_public
        this.profileImage = p.avatar_url || ''
        if (p.avatar_look && !hasPendingLook(getContext(this))) this.look = normalized(p.avatar_look)
        this.following = result.following_count
        this.fans = result.follower_count
        this.annualSnapshot = result.annual
        if (this.route==='edit' && !this.loaded) this.beginEditing()
        this.loaded = true
      } catch (_) {
        if (!this.valid() || seq!==this.request) return
        this.hint = '资料加载失败，轻点重试'
      }
    }
    const totals = yearSummary(this.recent,this.annualSnapshot)
    this.months = totals.months
    this.count = totals.count
    this.km = totals.months.reduce((a:number,b:number) => a+b,0)/1000
    this.hours = totals.seconds/3600
    this.up = totals.ascent
  }

  private beginEditing():void {
    this.draftName = this.nickname
    this.draftBio = this.bio
    this.draftPublic = this.publicPage
    this.editError = ''
    if (this.route==='profile') this.editing = true
  }
  private closeEditor():void {
    if (this.route==='edit') this.navigate('back','')
    else this.editing = false
  }
  private async save():Promise<void> {
    if (!this.valid() || !this.loaded || this.busy || !this.draftName.trim()) return
    this.busy = true
    this.editError = ''
    try {
      await api.put('hiking/me/profile/', JSON.stringify({
        nickname:this.draftName.trim(),bio:this.draftBio,is_public:this.draftPublic
      }))
      if (!this.valid()) return
      this.nickname = this.draftName.trim()
      this.bio = this.draftBio
      this.publicPage = this.draftPublic
      this.closeEditor()
    } catch (_) {
      if (this.valid()) this.editError = '保存失败，请重试'
    } finally { if (this.valid()) this.busy = false }
  }

  private earned(m:Medal):boolean { return [this.count,this.km,this.up][m.slot] >= m.threshold }
  @Builder
  badge(m:Medal,side:number,details:boolean) {
    Stack({alignContent:Alignment.TopStart}) {
      Image($r('app.media.badges')).objectFit(ImageFit.Fill).width(side*3).height(side)
        .position({x:-m.slot*side,y:0}).opacity(details || this.earned(m) ? 1 : 0.74)
        .saturate(details || this.earned(m) ? 1 : 0.55)
      if (!details && !this.earned(m)) {
        Stack() {
          Path().commands('M6 10V7A6 6 0 1 1 18 7V10H20V22H4V10Z M9 10H15V7A3 3 0 1 0 9 7Z')
            .width('24px').height('24px').fill(INK).scale({x:vp2px(0.43*this.headerScale),y:vp2px(0.43*this.headerScale)})
        }.width(20*this.headerScale).height(20*this.headerScale).backgroundColor('#E8F5F5F6').borderRadius(10).position({x:side-20*this.headerScale,y:side-20*this.headerScale})
      }
    }.width(side).height(side).clip(true)
  }
  private number(n:number):string { return String(Math.round(n*10)/10) }
  @Builder
  avatar(diameter:number) {
    Stack({alignContent:Alignment.Top}) {
      if (this.profileImage) {
        Image(this.profileImage).width(diameter).height(diameter).objectFit(ImageFit.Cover)
      } else {
        Character({look:this.look,portrait:true,yaw:0}).width('100%').height('100%')
      }
    }.width(diameter).height(diameter).clip(true).backgroundColor('#C5E7D7')
      .borderRadius(diameter/2).border({color:'#F7FFFFFF',width:2*this.headerScale})
  }
  @Builder
  hero() {
    Stack({alignContent:Alignment.BottomEnd}) {
      Image($r('app.media.meadow')).width('100%').height('100%').objectFit(ImageFit.Fill)
      Column().height('100%').width('100%').linearGradient({angle:86,colors:[['#DEFFFFFF',0],['#9EFFFFFF',0.345],['#00FFFFFF',0.69]]})
      Column().height('100%').width('100%').linearGradient({angle:180,colors:[['#00FFFFFF',0.85],['#FFFFFFFF',1]]})
      Column({space:6*this.headerScale}) {
        this.avatar(60*this.headerScale)
        Row({space:4}) {
          Text(this.formal ? this.nickname || api.displayName || '我的' : '登录').fontWeight(FontWeight.Bold)
            .fontSize(22*this.headerScale).maxLines(2).flexShrink(1)
          if (this.verified) { Text('✓').fontSize(17).fontColor('#2478EA').accessibilityText('已认证') }
          if (this.formal) {
            Stack() {
              Path().commands('M4 16L16 4Q18 2 20 4Q22 6 20 8L8 20L3 21Z M15 5L19 9 M4 16L8 20')
                .width('24px').height('24px').scale({x:vp2px(15*this.headerScale)/24,y:vp2px(15*this.headerScale)/24})
                .stroke(INK).strokeWidth('1.9px').strokeLineJoin(LineJoinStyle.Round).fill(Color.Transparent)
            }.width(36*this.headerScale).height(44*this.headerScale).accessibilityText('编辑资料')
          }
        }.height(44*this.headerScale).id('profile-account')
          .enabled(!this.formal || (this.loaded && !this.refreshing))
          .onClick(() => {
            if (this.formal) this.beginEditing()
            else this.navigate('login','')
          })
          .bindSheet($$this.editing,this.editor(),{
            height:this.editorHeight,dragBar:false,showClose:false,backgroundColor:'#F2F2F7',
            maskColor:'#33000000',
            onWillDismiss:(action:DismissSheetAction) => { if (!this.busy) action.dismiss() },
            onDisappear:() => { if (this.valid()) this.load() }
          })
        if (this.formal) {
          Row({space:5}) {
            Text(this.following.toString()).fontWeight(FontWeight.Bold).fontSize(15*this.headerScale)
            Text('关注').fontSize(15*this.headerScale).margin({right:7})
            Text(this.fans.toString()).fontWeight(FontWeight.Bold).fontSize(15*this.headerScale)
            Text('粉丝').fontSize(15*this.headerScale)
          }
        }
        Row({space:6}) {
          LineIcon({name:'hanger',side:20})
          Text('徒步形象').fontSize(15*this.headerScale).fontWeight(FontWeight.Bold).fontColor(PINE)
          Text('›').fontSize(17).fontWeight(FontWeight.Bold).fontColor(PINE)
        }.padding({left:14,right:14}).height(40*this.headerScale).backgroundColor('#E3FFFFFF').borderRadius(21).margin({top:8*this.headerScale})
          .onClick(() => this.navigate('wardrobe','')).id('profile-wardrobe')
      }.width('100%').padding({left:20*this.headerScale,right:166*this.headerScale,bottom:62*this.headerScale}).alignItems(HorizontalAlign.Start)
      Stack({alignContent:Alignment.Bottom}) {
        Ellipse().width(96*this.headerScale).height(15*this.headerScale).fill('#3D000000')
          .blur(5).margin({bottom:17*this.headerScale})
        Character({look:this.look,yaw:this.angle,paused:this.editing || this.awards}).width('100%').height('100%')
      }.width(166*this.headerScale).height(224*this.headerScale).margin({right:8,bottom:30*this.headerScale})
        .gesture(PanGesture({direction:PanDirection.Horizontal}).onActionStart(() => { this.originYaw = this.angle })
          .onActionUpdate((e:GestureEvent) => { this.angle = (this.originYaw+e.offsetX*180/(Math.PI*92))%360 }))
        .accessibilityText('外观与装备').onClick(() => this.navigate('wardrobe',''))
    }.width('100%').height(342*this.headerScale).clip(true)
  }

  @Builder
  metric(value:string,label:string) {
    Column({space:4*this.headerScale}) {
      Text(value).fontSize(20*this.headerScale).lineHeight(24*this.headerScale).fontWeight(FontWeight.Medium)
        .maxLines(1).minFontSize(12*this.headerScale).maxFontSize(20*this.headerScale)
      Text(label).fontColor('#87878D').lineHeight(15*this.headerScale).fontSize(12*this.headerScale)
    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
  }
  @Builder
  quick(label:string,dest:string) {
    Column({space:9*this.headerScale}) {
      LineIcon({name:dest,side:21})
      Text(label).fontSize(13*this.headerScale).fontWeight(FontWeight.Medium)
    }.layoutWeight(1).height(51*this.headerScale).justifyContent(FlexAlign.Center).id('profile-'+dest)
      .onClick(() => this.navigate(dest === 'plans' && !this.formal ? 'login' : dest,''))
  }
  @Builder
  medals(expanded:boolean) {
    Column({space:18*this.headerScale}) {
      Row() {
        Text('我的勋章').layoutWeight(1).fontSize(17*this.headerScale).lineHeight(21*this.headerScale).fontWeight(FontWeight.Medium)
        Text(this.medalsList.filter((m:Medal) => this.earned(m)).length + ' / ' + this.medalsList.length + (expanded ? '' : '  ›'))
          .fontColor(PINE).fontSize(15*this.headerScale)
      }
      if (expanded) {
        ForEach(this.medalsList,(m:Medal) => {
          Row({space:14}) {
            this.badge(m,58*this.headerScale,true)
            Column({space:7}) {
              Row() {
                Text(m.title).fontWeight(FontWeight.Bold).fontSize(17*this.headerScale).layoutWeight(1)
                if (this.earned(m)) {
                  Text('✓').fontColor(Color.White).fontSize(11*this.headerScale).fontWeight(FontWeight.Bold)
                    .width(16).height(16).textAlign(TextAlign.Center).backgroundColor(PINE).borderRadius(8)
                }
              }
              Text(this.targets[m.slot] + ' · ' + Math.floor(m.threshold)).fontSize(13*this.headerScale).fontColor(MUTE)
              Progress({value:Math.min(m.threshold,[this.count,this.km,this.up][m.slot]),total:m.threshold})
                .width('100%').color(PINE).backgroundColor('#19000000').style({strokeWidth:4})
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          }.accessibilityText(m.title+(this.earned(m) ? '，已获得' : '，未获得'))
        })
      } else {
        Row({space:8*this.headerScale}) {
          ForEach(this.medalsList,(m:Medal) => {
            Column({space:8}) {
              this.badge(m,76*this.headerScale,false)
              Text(m.title).fontSize(13*this.headerScale)
            }.layoutWeight(1).accessibilityText(m.title+(this.earned(m) ? '，已获得' : '，未获得'))
          })
        }
      }
    }.width('100%').padding({top:expanded ? 0 : 4*this.headerScale,bottom:expanded ? 0 : 15*this.headerScale})
  }
  @Builder
  awardSheet() {
    Scroll() {
      Column() {
        this.medals(true)
      }.width('100%').padding({left:24,right:24,top:8,bottom:24})
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off).backdropBlur(24)
  }

  @Builder
  utility(dest:string,label:string) {
    Row({space:9}) {
      LineIcon({name:dest,side:20,tint:INK})
      Text(label).fontSize(17*this.headerScale).layoutWeight(1)
      Text('›').fontColor(MUTE).fontSize(22)
    }.height(44).width('100%').id('profile-'+dest)
      .onClick(() => {
        if (dest === 'import') this.navigate('history','import')
        else this.navigate(this.formal ? dest : 'login','')
      })
  }

  @Builder
  dashboard() {
    Stack({alignContent:Alignment.Bottom}) {
      Refresh({refreshing:this.refreshing}) {
        Scroll(this.listScroller) {
          Column() {
            this.hero()
            Column({space:10*this.headerScale}) {
              if (this.formal && this.pending>0) {
                Row({space:10}) {
                  LineIcon({name:'cloud',side:21})
                  Column({space:3}) {
                    Text(this.refreshing ? '正在同步' : this.syncFailed ? '同步暂未完成' : '等待同步').fontSize(15*this.headerScale)
                    Text(this.pending+' 条轨迹变更待同步').fontSize(15*this.headerScale).fontColor(MUTE)
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  if (!this.refreshing) {
                    Button('重试').fontSize(15*this.headerScale).fontColor(PINE).height(44).backgroundColor(Color.Transparent).onClick(() => this.refresh())
                  }
                }.width('100%').id('profile-sync')
              }
              if (this.hint) { Text(this.hint).fontColor(PINE).onClick(() => this.load()) }
              if (this.bio) { Text(this.bio).fontColor('#87878D').fontSize(15*this.headerScale).lineHeight(19*this.headerScale).margin({bottom:4*this.headerScale}) }
              if (this.hidden) { Text('管理员已暂时隐藏你的主页。').fontSize(13*this.headerScale).fontColor(MUTE) }
              Row() {
                Text('今年的徒步').fontSize(17*this.headerScale).lineHeight(21*this.headerScale).fontWeight(FontWeight.Medium)
                if (this.formal && !this.loaded) { Text('  本机记录').fontSize(12*this.headerScale).fontColor(MUTE) }
                Blank()
                Row({space:6}) {
                  Stack() {
                    Path().commands(this.monthly ? 'M3 16L12 7L21 16' : 'M2 11H6V21H2ZM10 6H14V21H10ZM18 2H22V21H18Z')
                      .width('24px').height('24px').scale({x:vp2px(14)/24,y:vp2px(14)/24})
                      .stroke(PINE).strokeWidth(this.monthly ? '3px' : '1.6px').strokeLineCap(LineCapStyle.Round)
                      .strokeLineJoin(LineJoinStyle.Round).fill(Color.Transparent)
                  }.width(14).height(14)
                  Text('月度趋势').fontSize(13*this.headerScale).fontColor(PINE).fontWeight(FontWeight.Medium)
                }.accessibilityText(this.monthly ? '收起月度趋势' : '展开月度趋势')
                  .onClick(() => {
                    this.getUIContext().animateTo({duration:240,curve:Curve.EaseInOut},() => { this.monthly = !this.monthly })
                  }).id('profile-months')
              }.width('100%')
              Row({space:4*this.headerScale}) {
                Text(this.number(this.km)).fontColor(PINE).fontSize(49*this.headerScale).fontWeight(FontWeight.Bold)
                  .maxLines(1).minFontSize(27*this.headerScale).maxFontSize(49*this.headerScale).constraintSize({maxWidth:'53%'})
                Text('km').fontColor(PINE).fontSize(22*this.headerScale).fontWeight(FontWeight.Bold).margin({top:19*this.headerScale})
                Trend({values:this.months}).layoutWeight(1).margin({left:12*this.headerScale})
              }.height(60*this.headerScale).margin({top:6*this.headerScale,bottom:6*this.headerScale})
              Row({space:8*this.headerScale}) {
                this.metric(String(this.count),'次数')
                this.metric(Math.round(this.up) + ' m','累计爬升')
                this.metric(this.number(this.hours) + ' h','时长')
              }
              if (this.monthly && !this.count) {
                Text('今年暂无徒步数据').fontSize(13*this.headerScale).fontColor(MUTE).margin({top:7,bottom:5})
                  .transition(TransitionEffect.OPACITY)
              } else if (this.monthly) {
                Row({space:4}) {
                  ForEach(this.months,(v:number,i:number) => {
                    Column({space:5}) {
                      if (this.months.filter((m:number) => m>0).length<2) {
                        Column().width('95%').height(6).backgroundColor(v>0 ? PINE : '#2A808482').borderRadius(4)
                      } else {
                        Column().width('82%').height(v*50/Math.max(1,...this.months)).backgroundColor('#A600634D').borderRadius(4)
                      }
                      Text(String(i+1)).fontSize(11*this.headerScale).fontColor(v>0 ? PINE : MUTE)
                    }.layoutWeight(1).accessibilityText((i+1)+' 月，'+this.number(v/1000)+' 公里')
                  }, (v:number,i:number) => i+'-'+v+'-'+Math.max(1,...this.months)+'-'+this.months.filter((m:number) => m>0).length)
                }.alignItems(VerticalAlign.Bottom).width('100%').margin({top:7,bottom:5}).transition(TransitionEffect.OPACITY)
              }
              Divider().color('#DADADD').strokeWidth(0.65).margin({top:5*this.headerScale,bottom:5*this.headerScale})
              Row({space:4*this.headerScale}) {
                this.quick('路线与活动','history')
                this.quick('收藏线路','favorites')
                this.quick('离线下载','offline')
                this.quick('我的计划','plans')
              }
              Divider().color('#DADADD').strokeWidth(0.65).margin({top:8*this.headerScale})
              if (this.medalsList.length) {
                Column() { this.medals(false) }.width('100%').id('profile-awards')
                  .onClick(() => { this.awards=true })
              }
              Row() {
                Text('最近徒步').id('recent').fontSize(17*this.headerScale).fontWeight(FontWeight.Medium).layoutWeight(1)
                Text('全部记录 ›').fontSize(15*this.headerScale).fontColor(PINE).onClick(() => this.navigate('history',''))
              }
              if (!this.recent.length) {
                Column({space:8}) {
                  Glyph({type:'walk',side:58,color:'#89898E'})
                  Text('还没有徒步记录').fontWeight(FontWeight.Bold).fontSize(21*this.headerScale).margin({top:10})
                  Text('完成第一次徒步后，轨迹和照片会显示在这里。').fontColor(MUTE)
                    .fontSize(15*this.headerScale).width(234*this.headerScale).textAlign(TextAlign.Center)
                  Button('去记录').height(30).fontSize(14*this.headerScale).backgroundColor(PINE).margin({top:10})
                    .onClick(() => this.navigate('recording','')).id('recent-record')
                }.height(242*this.headerScale).width('100%').justifyContent(FlexAlign.Center)
              }
              ForEach(this.recent.slice(0,3),(h:Hike) => {
                RecentHike({record:h,navigate:this.navigate,update:() => {
                  this.recent = session.history().filter((record:Hike) => !record.imported)
                  this.load()
                }})
              },(h:Hike) => h.id+'-'+h.cloudRevision+'-'+h.reviewPending)
              Divider().color('#19000000')
              this.utility('import','导入')
              this.utility('newPlan','发起队伍')
              RecommendedHikers({navigate:this.navigate})
            }.padding({left:20*this.headerScale,right:20*this.headerScale,top:14*this.headerScale,bottom:128}).alignItems(HorizontalAlign.Start)
          }
        }.scrollBar(BarState.Off).width('100%').height('100%').edgeEffect(EdgeEffect.Spring,{alwaysEnabled:true})
      }.width('100%').height('100%').onRefreshing(() => this.refresh())
      Row() {
        Blank()
        Row() {
          if (this.formal) {
            Stack() { LineIcon({name:'eye',tint:INK,side:26}) }.width(56*this.headerScale).height(44*this.headerScale).accessibilityText('预览主页')
              .onClick(() => {
                if (this.publicPage && this.publicId && !this.hidden) this.navigate('people',this.publicId)
                else this.navigate('publicProfile','')
              })
          }
          Stack() { LineIcon({name:'settings',tint:INK,side:23}) }.width((this.formal?56:44)*this.headerScale).height(44*this.headerScale).accessibilityText('设置')
            .onClick(() => this.navigate('settings','')).id('profile-settings')
        }.backgroundColor('#88FFFFFF').backdropBlur(14).border({width:0.5,color:'#33000000'}).borderRadius(23)
      }.padding({right:16*this.headerScale}).width('100%').position({x:0,y:62*this.headerScale}).hitTestBehavior(HitTestMode.Transparent)
      TrailTabs({selected:'profile',navigate:this.navigate})
    }.width('100%').height('100%')
      .onAreaChange((_old:Area,next:Area) => {
        this.headerScale = profileScale(Number(next.width))
        if (Number(next.height)>0 && !this.editing) this.editorHeight = Number(next.height)-62*this.headerScale
      })
      .bindSheet($$this.awards,this.awardSheet(),{
        // The native container counts the drag handle and bottom inset in the detent.
        height:394*this.headerScale,detents:[394*this.headerScale,SheetSize.LARGE],dragBar:true,showClose:false,
        backgroundColor:'#D8F8F9FA',maskColor:'#33000000'
      })
  }

  @Builder
  editNote(note:string) {
    Text(note).fontSize(13*this.headerScale).lineHeight(17*this.headerScale).fontColor(MUTE)
      .padding({top:8*this.headerScale,left:20*this.headerScale,right:20*this.headerScale,bottom:22*this.headerScale})
  }

  @Builder
  editor() {
    Column() {
      Row() {
        Button('取消').backgroundColor('#BBFFFFFF').fontSize(17*this.headerScale).fontColor(PINE)
          .padding({left:5,right:5}).width(68*this.headerScale).height(44*this.headerScale).border({color:'#1D000000',width:0.5})
          .enabled(!this.busy).onClick(() => this.closeEditor())
        Text('编辑资料').fontSize(17*this.headerScale).fontWeight(FontWeight.Medium).layoutWeight(1).textAlign(TextAlign.Center)
        Button('保存').backgroundColor('#BBFFFFFF').fontSize(17*this.headerScale).fontColor(PINE)
          .padding({left:5,right:5}).width(68*this.headerScale).height(44*this.headerScale).border({color:'#1D000000',width:0.5})
          .enabled(this.loaded && !this.busy && !!this.draftName.trim()).onClick(() => this.save())
      }.width('100%').padding({top:(this.route==='edit'?78:16)*this.headerScale,bottom:12*this.headerScale})
      Scroll() {
        Column() {
          if (this.formal) {
            Portrait({photoUrl:$profileImage,look:this.look,unit:this.headerScale})
            this.editNote('头像与账号共用，修改后单独保存。')
          }
          Column() {
            TextInput({text:this.draftName,placeholder:'昵称'}).maxLength(24).fontSize(17*this.headerScale)
              .height(52*this.headerScale).padding(0).backgroundColor(Color.White).borderRadius(0)
              .onChange((v:string) => { this.draftName = v })
            Divider().color('#DADADD').strokeWidth(0.65)
            TextArea({text:this.draftBio,placeholder:'个人简介'}).maxLength(120).fontSize(17*this.headerScale)
              .constraintSize({minHeight:72*this.headerScale,maxHeight:136*this.headerScale})
              .padding({left:0,right:0,top:13*this.headerScale,bottom:13*this.headerScale}).backgroundColor(Color.White).borderRadius(0)
              .onChange((v:string) => { this.draftBio = v })
          }.padding({left:20*this.headerScale,right:20*this.headerScale}).borderRadius(26*this.headerScale)
            .backgroundColor(Color.White).enabled(this.loaded && !this.busy)
          this.editNote('昵称最多 24 字，简介最多 120 字。')
          Row() {
            Text('公开主页').fontSize(17*this.headerScale).layoutWeight(1)
            Toggle({type:ToggleType.Switch,isOn:this.draftPublic}).selectedColor(PINE)
              .width(63*this.headerScale).height(28*this.headerScale)
              .onChange((v:boolean) => { this.draftPublic = v })
          }.padding({left:20*this.headerScale,right:20*this.headerScale}).width('100%').height(52*this.headerScale)
            .borderRadius(26*this.headerScale).backgroundColor(Color.White).enabled(this.loaded && !this.busy)
          this.editNote('主页默认公开。关闭后，其他人无法查看你的主页，已发布的线路仍然公开。年度数据仅自己可见。')
          if (this.editError) { Text(this.editError).fontColor('#E04039') }
          if (this.hint) { Text(this.hint).fontColor(PINE).onClick(() => this.load()) }
        }.width('100%').padding({top:32*this.headerScale,bottom:44}).alignItems(HorizontalAlign.Start)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor('#F2F2F7')
      .padding({left:16*this.headerScale,right:16*this.headerScale})
  }

  build() {
    if (this.route === 'profile') {
      this.dashboard()
    } else if (this.route==='edit') {
      this.editor()
    } else {
      Scroll() {
        Column({space:16}) {
          NavTitle({title:'公开主页',back:() => this.navigate('back','')})
          Column({space:8}) {
            this.avatar(82)
            Text('徒步形象').fontColor(PINE).fontSize(14)
          }.width('100%').alignItems(HorizontalAlign.Start).padding(18).backgroundColor(Color.White)
            .borderRadius(24).onClick(() => this.navigate('wardrobe',''))
          Text(this.nickname).fontSize(24).fontWeight(FontWeight.Bold)
          Text(this.bio).fontColor(MUTE)
          Text(this.publicPage ? '主页已公开' : '主页仅自己可见').fontColor(PINE)
          if (this.hint) { Text(this.hint).fontColor(PINE).onClick(() => this.load()) }
        }.padding({left:16,right:16,bottom:56}).width('100%').alignItems(HorizontalAlign.Start)
      }.width('100%').height('100%').align(Alignment.Top).backgroundColor('#F2F2F7')
    }
  }
}
