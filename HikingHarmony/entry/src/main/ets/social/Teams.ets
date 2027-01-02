import { mountSocialBack, unmountSocialBack } from './SocialBack'
import { ApiError } from '../core/Protocol'
import { api } from '../core/Api'
import { CARD, PAPER, IM, MUTED, PINE, Team, Plan, Plans, Person, teamAttention, canConfirmTeam, teamAction, teamSummary, SymbolIcon, Portrait, Navigate, Header, upcoming, statusText,
  dateTime, teamRoom, teamTime, planDeparture, encode, errorLabel, uuid } from './Common'

interface JoinCode { code:string, action:string }
interface JoinToken { token:string }
interface PlanAction { revision:number, reason?:string }
interface ApplicationPayload { itinerary_revision:number, rules_accepted:boolean, note?:string }
interface WithdrawPayload { keep_solo:boolean }
interface ReconfirmPayload { itinerary_revision:number, decision:string }

const actions: Record<string,string> = {'apply':'申请加入','refresh':'更新申请','reconfirm':'接受新安排',
  'withdraw':'退出行程','confirm':'确认成行','publish':'发布计划','close_signup':'停止报名','cancel':'取消行程'}
const mineScopes: string[] = ['organized','joined','applications','drafts']
const difficulties: string[] = ['','easy','moderate','hard','expert']
const heights: number[] = [67.2,62.4,56.9,53.5,43.8,39.7,32.5,20.5]
const offsets: number[] = [20.4,30.6,36.8,45.3,46.6,57.1,63.3,71.5]

@Component
export struct Landscape {
  @Prop count: number = 0
  build() {
    Stack() {
      Image($r('app.media.team_mountain')).width('100%').aspectRatio(2).objectFit(ImageFit.Contain)
      ForEach(offsets.slice(0,Math.min(this.count,8)), (x:number,i:number)=>{
        Stack() {
          Row().width(4).height(4).borderRadius(2).backgroundColor('#0F4235').position({x:6,y:0})
          Path().commands('M7 6 L4 11 L1 15 M4 11 L9 12 L10 17 M7 7 L11 9 L14 5 M14 5 L13 17 M4 5 L2 9'.replace(/[0-9]+/g,(v:string)=>String(this.getUIContext().vp2px(Number(v)))))
            .fill(Color.Transparent).stroke('#0F4235').strokeWidth(2).width(16).height(19)
        }.width(16).height(19).position({x:x+'%',y:heights[i]+'%'}).translate({x:-8,y:-19})
      })
    }.width('100%').aspectRatio(2)
  }
}

@Component
export struct Teams {
  @Prop route: string = 'teams'
  @Prop target: string = ''
  navigate: Navigate = () => {}
  @State plans: Plan[] = []
  @State current?: Plan = undefined
  @State team?: Team = undefined
  @State index: number = 0
  @State cursor: string = ''
  @State busy: boolean = false
  @State error: string = ''
  @State seats: boolean = false
  @State confirm: string = ''
  @State note: string = ''
  @State accepted: boolean = false
  @State code: string = ''
  private selectedPlan: string = ''
  private confirmationKeys: Map<string, string> = new Map<string, string>()
  private sequence: number = 0
  private poll: number = -1

  private handleBack = (): boolean => {
    if (!this.confirm) return false
    this.confirm = ''
    return true
  }

  aboutToAppear(): void {
    mountSocialBack(this.handleBack)
    if (this.route === 'joinTeam') {
      this.code = this.target
      if (this.code) this.join('preview')
    } else this.fetch()
  }
  aboutToDisappear(): void {
    unmountSocialBack(this.handleBack)
    this.sequence++
    clearTimeout(this.poll)
  }
  private go(name: string, id: string = ''): void {
    if ((!api.token || api.guest) && !['team','findTeams','joinTeam','back'].includes(name)) this.navigate('login','')
    else this.navigate(name,id)
  }
  private async fetch(more: boolean = false): Promise<void> {
    const nonce = ++this.sequence
    this.busy = true
    this.error = ''
    try {
      if (this.route === 'team') {
        const detail = JSON.parse(await api.get('hiking/plans/'+this.target+'/')) as Plan
        if (nonce === this.sequence) this.current = detail
        return
      }
      if (this.route === 'teams' && api.token && !api.guest) {
        const mine = JSON.parse(await api.get('hiking/me/plans/?view=home&scope=all&limit=12')) as Plans
        if (nonce !== this.sequence) return
        const sorted = upcoming(mine.items,Date.now(),this.selectedPlan)
        if (sorted[0]?.id !== this.selectedPlan) this.selectedPlan = ''
        this.team = undefined
        this.plans = sorted.slice(1)
        this.current = sorted[0]
        if (this.current) {
          if (this.current.role === 'organizer' || this.current.application_status === 'accepted') {
            try {
              const detail = await teamRoom(this.current.id)
              if (nonce === this.sequence) this.team = detail
            } catch (_) {}
          }
          return
        }
      }
      let path = 'hiking/plans/?limit=20'
      if (this.route === 'plans') path = 'hiking/me/plans/?scope='+mineScopes[this.index]
      else if (this.route === 'teams') path = 'hiking/plans/?limit=5&seats_available=true&from='+encodeURIComponent(new Date().toISOString())
      else {
        if (this.index) path += '&difficulty='+difficulties[this.index]
        if (this.seats) path += '&seats_available=true'
        if (this.target) path += '&destination_id='+encodeURIComponent(this.target)
      }
      const page = JSON.parse(await api.get(path+(more?'&cursor='+encodeURIComponent(this.cursor):''))) as Plans
      if (nonce !== this.sequence) return
      this.plans = more ? this.plans.concat(page.items) : page.items
      this.cursor = page.next_cursor ?? ''
    } catch (e) {
      if (nonce === this.sequence) this.error = errorLabel(e as Error)
    } finally {
      if (nonce === this.sequence) this.busy=false
    }
  }

  private async join(action: string): Promise<void> {
    if (this.busy) return
    const token = this.code.trim().replace(/^hiking:\/\/invite\//,'')
    const isCode = /^[0-9]{6}$/.test(token)
    if (!isCode && !/^[0-9a-f-]{36}\.[0-9a-f]{64}$/.test(token)) {
      this.error='请输入六位队伍码或有效邀请链接'
      return
    }
    if ((!api.token || api.guest) && (isCode || action !== 'preview')) {
      this.navigate('login','')
      return
    }
    const nonce = ++this.sequence
    this.busy=true
    clearTimeout(this.poll)
    try {
      const path = isCode ? IM+'plan-live/join/' : 'hiking/invites/'+(action==='preview'?'preview/':'redeem/')
      const value = JSON.parse(await api.post(path,isCode ? encode<JoinCode>({code:token,action:action}) : encode<JoinToken>({token:token}),uuid())) as Team
      if (nonce !== this.sequence) return
      this.error=''
      this.team = value
      if (!isCode && action!=='preview') this.go('team',value.plan_id)
      if (isCode && value.status==='pending') this.poll=setTimeout(()=>this.join('status'),7000)
    } catch (e) {
      if(nonce===this.sequence)this.error=errorLabel(e as Error)
    } finally {
      if(nonce===this.sequence)this.busy=false
    }
  }

  private async apply(p: Plan): Promise<void> {
    if (this.busy) return
    if (!api.token || api.guest) {
      this.navigate('login','')
      return
    }
    const action = this.confirm
    if (!actions[action]) return
    let path=action.replace('_','-')
    let data=encode<PlanAction>({revision:p.revision})
    if(action==='apply') {
      path='applications'
      data=encode<ApplicationPayload>({itinerary_revision:p.itinerary_revision,rules_accepted:this.accepted,note:this.note})
    } else if (action==='refresh') {
      path='my-application/refresh'
      data=encode<ApplicationPayload>({itinerary_revision:p.itinerary_revision,rules_accepted:this.accepted})
    } else if (action==='withdraw') {
      path='my-application/withdraw'
      data=encode<WithdrawPayload>({keep_solo:false})
    } else if (action==='reconfirm') {
      path='my-application/reconfirm'
      data=encode<ReconfirmPayload>({itinerary_revision:p.itinerary_revision,decision:'accept'})
    } else if (action==='cancel') data=encode<PlanAction>({revision:p.revision,reason:this.note.trim()})
    this.busy=true
    try {
      await api.post('hiking/plans/'+p.id+'/'+path+'/',data,uuid())
      this.confirm=''
      this.note=''
      this.accepted=false
      if (action==='withdraw') this.go('back')
      else await this.fetch()
    } catch(e) {
      this.error=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }

  @Builder
  private link(icon:string,label:string,target:string,id:string='') {
    Row({space:10}) {
      if(['plans','findTeams','joinTeam'].includes(target)){
        SymbolIcon({symbol:target==='plans'?'calendar':target==='findTeams'?'search':'join',side:19})
      } else {
        Text(icon).fontSize(20).fontColor(PINE)
      }
      Text(label).fontSize(16).layoutWeight(1)
      SymbolIcon({symbol:'chevron',side:14,tint:'#B5B5BA'})
    }.height(49).width('100%').border({width:{bottom:0.6},color:'#E0E0E3'}).onClick(()=>this.go(target,id))
  }
  @Builder
  private card(p:Plan,departure:string) {
    Row({space:12}) {
      Column() {
        Text(departure.replace(/^.*年/,'').replace(/月.*/, '月')).fontColor('#1A3E30').fontWeight(FontWeight.Bold).fontSize(12)
        Text(departure.replace(/^.*月/, '').split(' ')[0]).fontColor('#1A3E30').fontWeight(FontWeight.Bold).fontSize(21)
      }.width(48).height(54).justifyContent(FlexAlign.Center).backgroundColor('#E1EADC').borderRadius(10)
      Column({space:6}) {
        Text(p.title || p.destination_name || '徒步计划').fontSize(17).fontWeight(FontWeight.Bold)
        Row({space:8}){
          SymbolIcon({symbol:'route',side:19,tint:'#5E7367',pen:1.4})
          Text(p.destination_name || '尚未设置目的地').fontSize(14).fontColor('#5E7367')
        }
        Text(departure).fontSize(13).fontColor('#5E7367')
        Text(statusText(p)).fontColor('#204031').fontSize(12).fontWeight(FontWeight.Bold).backgroundColor('#E2EADC')
          .borderRadius(13).padding({left:8,right:8,top:4,bottom:4})
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      SymbolIcon({symbol:'chevron',side:15,tint:'#BBBBBE'}).alignSelf(ItemAlign.Center)
    }.padding(20).borderRadius(26).width('100%').backgroundColor(CARD).alignItems(VerticalAlign.Top)
      .margin({bottom:12}).onClick(()=>this.go('team',p.id))
  }

  private async confirmCurrent(p: Plan): Promise<void> {
    if (this.busy || this.current?.id !== p.id || !canConfirmTeam(p)) return
    this.busy = true
    this.error = ''
    const operation = p.id + '-' + p.revision
    const key = this.confirmationKeys.get(operation) ?? uuid()
    this.confirmationKeys.set(operation,key)
    try {
      await api.post('hiking/plans/'+p.id+'/confirm/',encode<PlanAction>({ revision:p.revision }),key)
      this.confirmationKeys.delete(operation)
      await this.fetch()
    } catch (e) {
      if ((e as ApiError).status === 409) await this.fetch()
      this.error = errorLabel(e as Error)
    } finally {
      this.busy = false
    }
  }

  @Builder
  private switchRow(p:Plan) {
    Column({space:8}) {
      Divider().margin({bottom:6})
      Row() {
        Text(p.title || p.destination_name).fontSize(17).fontWeight(FontWeight.Medium).layoutWeight(1)
        SymbolIcon({symbol:'chevron',side:14,tint:'#B5B5BA'})
      }
      Row() {
        Text(planDeparture(p)).fontSize(15).fontColor(MUTED).layoutWeight(1)
        Text(teamSummary(p)).fontSize(15).fontColor(MUTED)
      }
    }.width('100%').margin({bottom:20}).enabled(!this.busy).accessibilityDescription('切换到这个队伍')
      .onClick(()=>{this.selectedPlan=p.id;this.fetch()})
  }

  @Builder
  private home(p:Plan) {
    Column({space:8}) {
      if (p.meet_at || p.starts_at) {
        Text(teamTime(p,true)).fontSize(16).fontColor(MUTED)
      }
      if (teamAttention(p)) {
        Text(teamAttention(p)).fontSize(34).fontWeight(FontWeight.Bold)
      } else if (p.meet_at || p.starts_at) {
        Row({space:8}) {
          Text(teamTime(p,false)).fontSize(59).fontWeight(FontWeight.Medium)
          Text(p.meet_at?'集合':'出发').fontSize(21).fontWeight(FontWeight.Bold).margin({top:30})
        }
      }
      Row({space:8}) {
        Text(p.title || p.destination_name).fontSize(20).fontWeight(FontWeight.Medium)
        SymbolIcon({symbol:'chevron',side:15,tint:MUTED})
      }
      if (!teamAttention(p)) {
        Text(p.lifecycle === 'confirmed' ? '已成行' : canConfirmTeam(p) ?
          '人数已达标，待确认成行' : '等待成行').fontColor(MUTED).fontSize(17)
      }
      Landscape({count:this.team?.members?.length || 0})
    }.width('100%').alignItems(HorizontalAlign.Start).onClick(()=>this.go('team',p.id))
    if (this.team) {
      Row({space:8}) {
        Row({space:8}) {
          Stack({alignContent:Alignment.Start}) {
            ForEach(this.team.members.slice(0,4), (person:Person, index:number)=>{
              Stack() {
                Portrait({diameter:32,kind:'member',name:person.name,url:person.avatar_url||''})
              }.width(36).height(36).borderRadius(18).backgroundColor(Color.White).offset({x:index*25})
            })
          }.height(36).width(this.team.members.length ? 36+25*(Math.min(this.team.members.length,4)-1) : 0)
          Text(this.team.members.length+' 人同行').fontWeight(FontWeight.Medium).fontSize(17)
        }.layoutWeight(1).onClick(()=>this.go('team',p.id))
        if (this.team.role === 'leader') {
          Button({type:ButtonType.Circle}){SymbolIcon({symbol:'invite',side:21,tint:PINE,pen:1.4})}.height(36).width(36)
            .backgroundColor('#FBFBFB').border({width:0.6,color:'#1A000000'}).accessibilityText('邀请队友')
            .onClick(()=>this.go(p.visibility==='invite'?'invites':'team',p.id))
        }
        Button({type:ButtonType.Circle}){SymbolIcon({symbol:'chat',side:19,tint:PINE,pen:1.4})}.height(36).width(36)
          .backgroundColor('#FBFBFB').border({width:0.6,color:'#1A000000'}).accessibilityText('队伍聊天')
          .onClick(()=>this.go('teamChat',p.id))
      }.height(56).width('100%')
    }
    Button(){
      Row({space:10}){
        SymbolIcon({symbol:canConfirmTeam(p)?'checked':'calendar',side:22,tint:'#FFFFFF'})
        Text(canConfirmTeam(p) && this.busy ? '正在确认…' : teamAction(p))
          .fontWeight(FontWeight.Bold).fontColor(Color.White).fontSize(17)
      }
    }.width('100%').borderRadius(30).height(58).backgroundColor(PINE).margin({top:8,bottom:18})
      .id(canConfirmTeam(p)?'teams.confirm':'teams.detail').enabled(!this.busy)
      .onClick(()=>{
        if(canConfirmTeam(p)) this.confirmCurrent(p)
        else this.go('team',p.id)
      })
  }

  @Builder
  private confirmation(p:Plan) {
    if (this.confirm) {
      Column({space:12}) {
        Text(actions[this.confirm]+' · '+p.title).fontSize(18).fontWeight(FontWeight.Bold)
        if (this.confirm==='apply' || this.confirm==='cancel') {
          TextInput({text:this.note,placeholder:this.confirm==='apply'?'报名留言':'取消原因'})
            .maxLength(300).onChange((s:string)=>this.note=s)
        }
        if (this.confirm==='apply' || this.confirm==='refresh') {
          Row() {
            Checkbox().select(this.accepted).onChange((v:boolean)=>this.accepted=v)
            Text('已阅读并同意行程安排和报名要求').fontSize(14)
          }
        }
        Row({space:16}) {
          Button('取消').backgroundColor('#EBECEA').fontColor(PINE).onClick(()=>this.confirm='')
          Button('确认').backgroundColor(PINE).enabled(!this.busy &&
            (!(this.confirm==='apply' || this.confirm==='refresh') || this.accepted) &&
            (this.confirm!=='cancel'||!!this.note.trim())).onClick(()=>this.apply(p))
        }
      }.padding(18).backgroundColor(CARD).borderRadius(22).width('100%')
    }
  }
  @Builder
  private info(label:string, value:string) {
    if(value) {
      Row({space:12}) {
        Text(label).width(78).fontColor(MUTED).fontSize(15)
        Text(value).layoutWeight(1).fontSize(16)
      }.alignItems(VerticalAlign.Top).padding({top:9,bottom:9})
    }
  }
  @Builder
  private detail(p:Plan) {
    Text(p.title || p.destination_name).fontSize(29).fontWeight(FontWeight.Bold)
    Text(statusText(p)).fontColor(PINE).padding({top:8})
    Landscape()
    this.info('目的地',p.destination_name)
    this.info('线路',p.route_title)
    this.info('行程简介',p.intro || '')
    this.info('集合区域',p.public_meet_area || '')
    this.info('报名截止',dateTime(p.signup_ends_at))
    this.info('集合',dateTime(p.meet_at))
    this.info('出发',dateTime(p.starts_at))
    this.info('预计结束',dateTime(p.ends_eta))
    this.info('成行人数',p.min_people+' – '+p.max_people+' 人')
    this.info('参与要求',p.requirements || '')
    this.info('装备',p.equipment || '')
    this.info('交通',p.transport_note || '')
    this.info('取消说明',p.cancellation_note || '')
    this.info('取消原因',p.cancel_reason || '')
    if (p.cost_low_minor !== null && p.cost_low_minor !== undefined) {
      this.info('预计费用',(p.currency || 'CNY')+' '+p.cost_low_minor/100+' – '+(p.cost_high_minor || 0)/100)
    }
    if(p.allowed_actions.includes('briefing')) {
      this.link('▣','查看行前卡','briefing',p.id)
      if (p.visibility !== 'private') {
        this.link('☵','队伍聊天','teamChat',p.id)
      }
      if(p.lifecycle === 'confirmed') {
        this.link('↗','开始徒步','recording',p.route_id||'')
      }
    }
    if (p.allowed_actions.includes('edit')) {
      this.link('✎','编辑计划','editPlan',p.id)
    }
    if (p.allowed_actions.includes('manage')) {
      if (p.visibility === 'invite') {
        this.link('↗','邀请链接','invites',p.id)
      }
      this.link('☷','报名管理','applications',p.id)
    }
    ForEach(p.allowed_actions.filter((s:string)=>!!actions[s]),(key:string)=>{
      Button(actions[key]).backgroundColor(key==='cancel'||key==='withdraw'?'#A54637':PINE).height(50).width('100%')
        .margin({top:14}).onClick(()=>{this.note='';this.accepted=false;this.confirm=key})
    })
    this.confirmation(p)
  }
  @Builder
  private joinPage() {
    TextInput({text:this.code,placeholder:'六位队伍码或粘贴邀请链接'}).maxLength(512).enabled(!this.busy)
      .onChange((s:string)=>{this.code=s;this.error='';this.team=undefined;clearTimeout(this.poll)})
      .enterKeyType(EnterKeyType.Search).onSubmit(()=>this.join('preview'))
    Button('查看队伍').backgroundColor(PINE).margin({top:18,bottom:20}).onClick(()=>this.join('preview'))
    if (this.team) {
      Landscape()
      Text(this.team.title).fontWeight(FontWeight.Bold).fontSize(24)
      this.info('领队',this.team.leader_name || '')
      this.info('路线',this.team.route_title || '')
      this.info('集合区域',this.team.public_meet_area || '')
      this.info('出发',dateTime(this.team.starts_at))
      if(this.team.status==='pending') {
        Text('申请待审核').fontColor(PINE)
        Button('撤回申请').onClick(()=>this.join('withdraw'))
      } else if(this.team.status==='member') {
        Button('查看我的队伍').backgroundColor(PINE).onClick(()=>this.go('teamChat',this.team?.plan_id || ''))
      } else if (this.team.status==='rejected') {
        Text('申请未通过').fontColor(MUTED)
      } else {
        Button(this.code.trim().length===6?'申请加入':'查看行程').backgroundColor(PINE).enabled(!this.busy)
          .onClick(()=>this.join('apply'))
      }
    }
  }
  @Builder
  private scopes(labels:string[]) {
    Row() {
      ForEach(labels,(label:string,i:number)=>{
        Text(label).layoutWeight(1).textAlign(TextAlign.Center).fontSize(13).fontWeight(FontWeight.Medium)
          .height(26).backgroundColor(this.index===i?Color.White:Color.Transparent).borderRadius(14)
          .onClick(()=>{this.index=i;this.plans=[];this.cursor='';this.fetch()})
      })
    }.width('100%').height(30).padding(2).borderRadius(16).backgroundColor('#12000000').margin({bottom:18})
  }

  build() {
    Column() {
      if (this.route==='teams') {
        Row() {
          Text('队伍').layoutWeight(1).fontSize(31).fontWeight(FontWeight.Bold)
          Button({type:ButtonType.Circle}){SymbolIcon({symbol:'plus',side:19,tint:PINE})}.width(46).height(46).backgroundColor('#FAFAFA').fontSize(22)
            .border({width:0.6,color:'#20000000'}).fontColor(PINE).id('teams.create').accessibilityText('发起队伍').onClick(()=>this.go('newPlan',this.target))
        }.padding({left:22,right:22,top:16,bottom:16})
      } else {
        Header({title:this.route==='plans'?'我的计划':this.route==='team'?'同行计划':this.route==='joinTeam'?'输入队伍码':'找同行',
          glyph:this.route==='plans'?'♧':'',action:()=>this.go('notices'),back:()=>this.go('back')})
      }
      if (this.error) {
        Text(this.error+' · 重试').fontColor('#AC422D').padding(10).onClick(()=>{
          if(this.route==='joinTeam') this.join('preview')
          else this.fetch()
        })
      }
      Scroll() {
        Column() {
          if (this.route==='team') {
            if (this.current) {
              this.detail(this.current)
            }
          } else if (this.route==='joinTeam') {
            this.joinPage()
          } else {
            if (this.route==='teams') {
              if (this.current) {
                this.home(this.current)
              } else if (!this.busy) {
                Landscape()
                Text('找同行').fontSize(21).fontWeight(FontWeight.Bold).padding({top:12,bottom:16})
              }
            } else if (this.route==='plans') {
              this.scopes(['发起','参加','报名','草稿'])
              Text('＋  发起队伍').fontColor(PINE).width('100%').textAlign(TextAlign.Center).height(49)
                .backgroundColor(Color.White).borderRadius(26).margin({top:20,bottom:11}).onClick(()=>this.go('newPlan'))
              Text(['我发起的计划','我参加的计划','我的报名','草稿'][this.index]).fontColor(MUTED).padding({left:18,top:12,bottom:12})
            } else {
              this.scopes(['全部','简单','中等','困难','高强度'])
              Row() {
                Checkbox().select(this.seats).onChange((v:boolean)=>{this.seats=v;this.fetch()})
                Text('仅显示有余位').fontColor(PINE)
              }.margin({bottom:12})
            }
            if (this.route === 'teams' && this.current) {
              ForEach(this.plans,(p:Plan)=>{this.switchRow(p)},(p:Plan)=>JSON.stringify(p))
            } else {
              ForEach(this.plans,(p:Plan)=>{this.card(p,planDeparture(p))},(p:Plan)=>JSON.stringify(p))
            }
            if (!this.busy && !this.plans.length && !this.current) {
              Text('暂无计划').fontColor(MUTED).padding(20)
            }
            if(this.cursor && this.route!=='teams') {
              Text('加载更多').fontColor(PINE).padding(16).onClick(()=>this.fetch(true))
            }
            if(this.route==='teams') {
              this.link('⌕','找同行','findTeams',this.target)
              this.link('▦','加入队伍','joinTeam')
              this.link('▣','我的计划','plans')
            }
          }
          if (this.busy) {
            LoadingProgress().width(36).height(36).margin(16)
          }
        }.alignItems(HorizontalAlign.Start).width('100%').padding({left:this.route==='teams'?20:14,right:this.route==='teams'?20:14,top:this.route==='plans'?8:0,bottom:this.route==='teams'?94:28})
      }.layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
    }.height('100%').width('100%').padding({top:this.route==='teams'?56:48,bottom:this.route==='teams'?0:18})
      .backgroundColor(this.route==='plans'?PAPER:Color.White)
  }
}
