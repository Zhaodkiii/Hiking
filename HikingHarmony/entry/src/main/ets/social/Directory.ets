import { pasteboard } from '@kit.BasicServicesKit'
import { api } from '../core/Api'
import { IM, Navigate, Meeting, Plan, Person, Portrait, Message, Header, MUTED, PINE, encode, errorLabel,
  dateTime, stamp, uuid } from './Common'

interface ContactSettings { expected_revision:number, allow_stranger_dm:boolean }
interface InviteRequest { expires_at:string }
interface DirectRequest { contact_id:string }
interface RemoveParticipant { revision:number, reason:string }
interface ApplicationDecision { revision:number, decision:string }
interface ScheduleVersion { expected_version:number }
interface OutingResponse { id:string }

interface Entry {
  id: string
  contact_id: string
  avatar_url: string
  room_id: string
  plan_id: string
  name: string
  title: string
  read_at?: string
  created_at: string
  message?: Message | string
  available?: boolean
  saved_id: string
  incoming: boolean
  state: string
  status: string
  day: string
  departure: string
  destination: string
  allowed_actions: string[]
  application_id: string
  revision: number
  note?: string
  user?: Person
  schedule_id: string
  send_at: string
  body: string
  version: number
  revoked_at?: string
  expires_at: string
  deep_link: string
  category: string
}
interface Page {
  items?: Entry[]
  invitations?: Entry[]
  announcements?: Entry[]
  next_cursor?: string
  next?: string
  allow_stranger_dm: boolean
  revision: number
  meeting?: Meeting
  destination_name: string
  route_title: string
  meet_at: string
  starts_at: string
  equipment: string
  requirements: string
  transport_note: string
  change_reason: string
}
const titles:Record<string,string> = {'contacts':'联系人','savedMessages':'收藏','notices':'行程通知',
  'outings':'同行邀请','privacyChat':'隐私与举报','reportCases':'举报记录','blocks':'已屏蔽用户',
  'applications':'报名管理','briefing':'行前卡','invites':'邀请链接','scheduled':'定时发送'}
const paths:Record<string,string> = {'contacts':IM+'friends/','savedMessages':IM+'me/saved/',
  'notices':'hiking/me/plan-notifications/','outings':'hiking/outings/','privacyChat':IM+'me/contact-settings/',
  'reportCases':IM+'me/cases/','blocks':IM+'me/blocks/','scheduled':IM+'me/scheduled/'}
const labels:Record<string,string> = {'approve':'同意报名','reject':'拒绝报名','remove':'移除队员',
  'accept':'同意同行','decline':'婉拒','leave':'取消同行','revoke':'撤回邀请','send':'立即发送',
  'unschedule':'取消定时发送','unsave':'取消收藏','revokeInvite':'撤销邀请链接','unblock':'解除屏蔽'}

@Component
export struct Directory {
  @Prop route: string = ''
  @Prop target: string = ''
  navigate: Navigate = () => {}
  @State rows: Entry[] = []
  @State page?: Page = undefined
  @State issue: string = ''
  @State loading: boolean = false
  @State cursor: string = ''
  @State generated: string = ''
  private path: string = ''
  aboutToAppear(): void {
    if (!titles[this.route]) {
      this.issue='链接无效'
      return
    }
    this.path=paths[this.route] || 'hiking/plans/'+this.target+'/'+this.route+'/'
    this.reload()
  }
  private async reload(more:boolean=false):Promise<void> {
    this.loading=true
    try {
      const value=JSON.parse(await api.get(this.path+(more?'?cursor='+encodeURIComponent(this.cursor):''))) as Page
      this.page=value
      const batch=value.items || value.invitations || value.announcements || []
      this.rows=more?this.rows.concat(batch):batch
      this.cursor=value.next_cursor||value.next||''
      this.issue=''
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.loading=false
    }
  }
  private async preference(on:boolean):Promise<void> {
    if(!this.page) return
    try {
      await api.patch(this.path,encode<ContactSettings>({expected_revision:this.page.revision,allow_stranger_dm:on}),uuid())
      this.reload()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    }
  }
  private async invite():Promise<void> {
    if(this.loading) return
    this.loading=true
    try {
      const plan=JSON.parse(await api.get('hiking/plans/'+this.target+'/')) as Plan
      const end=Math.min(Date.parse(plan.signup_ends_at),Date.now()+7*86400000)
      if(!Number.isFinite(end)||end<=Date.now()) throw new Error('报名未开放')
      const response=JSON.parse(await api.post(this.path,encode<InviteRequest>({expires_at:new Date(end).toISOString()}),uuid())) as Entry
      this.generated=response.deep_link
      await this.reload()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.loading=false
    }
  }
  private async act(r:Entry,action:string):Promise<void> {
    if(this.loading) return
    this.loading=true
    try {
      if(action==='chat') {
        const room=JSON.parse(await api.post(IM+'direct/',encode<DirectRequest>({contact_id:r.contact_id}),uuid())) as Entry
        this.navigate('chat',room.room_id)
        return
      }
      if(action==='read') {
        if(!r.read_at) await api.post(this.path+r.id+'/read/','{}',uuid())
        this.navigate('team',r.plan_id)
        return
      }
      if(action==='remove') {
        await api.post('hiking/plans/'+this.target+'/participants/'+r.application_id+'/remove/',
          encode<RemoveParticipant>({revision:r.revision,reason:'发起人移除'}),uuid())
      } else if(action==='approve'||action==='reject') {
        await api.post(this.path+r.application_id+'/decision/',encode<ApplicationDecision>({revision:r.revision,decision:action}),uuid())
      } else if(action==='send') {
        await api.post(this.path+r.schedule_id+'/send/',encode<ScheduleVersion>({expected_version:r.version}),uuid())
      } else if(action==='unschedule') {
        await api.delete(this.path+r.schedule_id+'/?expected_version='+r.version,'',uuid())
      } else if(action==='unsave') {
        await api.delete(this.path+r.saved_id+'/','',uuid())
      } else if(action==='unblock'||action==='revokeInvite') {
        await api.delete(this.path+r.id+'/','',uuid())
        this.generated=''
      } else if(['accept','decline','leave','revoke'].includes(action)) {
        await api.post('hiking/outings/'+action+'/',encode<OutingResponse>({id:r.id}),uuid())
      }
      await this.reload()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.loading=false
    }
  }

  private saved(r:Entry):string {
    if (!r.available || !r.message) return '内容已不可用'
    if (typeof r.message==='string') return r.message
    return r.message.body || '[图片或附件]'
  }
  @Builder
  private op(r:Entry,action:string) {
    Text(labels[action]).fontColor(PINE).fontSize(15).padding({top:10,bottom:10,right:15}).onClick(()=>{
      this.getUIContext().showAlertDialog({title:labels[action],message:'确定要继续吗？',
        primaryButton:{value:'取消',action:()=>{}},
        secondaryButton:{value:'确认',action:()=>this.act(r,action)}})
    })
  }
  @Builder
  private briefing(p:Page) {
    Column({space:10}) {
      Text(p.destination_name).fontSize(25).fontWeight(FontWeight.Bold)
      Text(p.route_title || '')
      Text('集合  '+dateTime(p.meet_at))
      Text('出发  '+dateTime(p.starts_at))
      if (p.meeting?.address) {
        Text('集合点  '+p.meeting.address)
      }
      if(p.meeting?.instructions) {
        Text('集合说明  '+p.meeting.instructions)
      }
      if(p.meeting?.emergency_guidance) {
        Text('应急说明  '+p.meeting.emergency_guidance)
      }
      if(p.equipment) {
        Text('装备  '+p.equipment)
      }
      if(p.requirements) {
        Text('要求  '+p.requirements)
      }
      if(p.transport_note) {
        Text('交通  '+p.transport_note)
      }
      if(p.change_reason) {
        Text('行程变化  '+p.change_reason)
      }
      Text('队伍公告').fontSize(19).fontWeight(FontWeight.Bold).padding({top:12})
    }.alignItems(HorizontalAlign.Start)
  }
  @Builder
  private row(r:Entry) {
    Column({space:8}) {
      if(this.route==='contacts') {
        Row({space:12}) {
          Portrait({name:r.name,url:r.avatar_url || ''})
          Text(r.name).layoutWeight(1)
          Text('私聊  ›').fontColor(PINE)
        }.onClick(()=>this.act(r,'chat'))
      } else if(this.route==='notices') {
        Column({space:8}) {
          Text(r.title+' · '+stamp(r.created_at)).fontWeight(r.read_at ? FontWeight.Normal : FontWeight.Bold)
          Text(typeof r.message==='string'?r.message:'').fontSize(15).fontColor(MUTED)
        }.alignItems(HorizontalAlign.Start).onClick(()=>this.act(r,'read'))
      } else if (this.route==='outings') {
        Text(r.incoming?r.name+' 邀请你同行':'已邀请 '+r.name).fontWeight(FontWeight.Bold)
        Text(r.day+' '+r.departure.slice(0,5)+' '+r.destination+' · '+r.title)
        Text(r.state==='pending'?(r.incoming?'待你处理':'等待对方确认'):r.state==='accepted'?'已同意同行':
          r.state==='declined'?'已婉拒':r.state==='revoked'?'邀请已撤回':'已结束').fontColor(MUTED)
        Row() {
          if(r.state==='accepted') {
            this.op(r,'leave')
          } else if(r.state==='pending'&&r.incoming) {
            this.op(r,'accept')
            this.op(r,'decline')
          } else if(r.state==='pending') {
            this.op(r,'revoke')
          }
          if(r.room_id) {
            Text('继续聊天').fontColor(PINE).onClick(()=>this.navigate('chat',r.room_id))
          }
        }
      } else if(this.route==='applications') {
        Text(r.user?.display_name || '徒友').fontWeight(FontWeight.Bold)
        Text(r.note || r.status)
        Row() {
          ForEach(r.allowed_actions,(key:string)=>{this.op(r,key)})
        }
      } else if(this.route==='savedMessages') {
        Text(this.saved(r)).maxLines(8).onClick(()=>{if(r.available)this.navigate('chat',r.room_id)})
        this.op(r,'unsave')
      } else if(this.route==='blocks') {
        Text(r.name)
        this.op(r,'unblock')
      } else if(this.route==='reportCases') {
        Text(r.category+' · '+r.state+' · '+stamp(r.created_at))
      } else if(this.route==='invites') {
        Text('到期时间  '+dateTime(r.expires_at))
        if(r.revoked_at) {
          Text('已撤销').fontColor(MUTED)
        } else {
          this.op(r,'revokeInvite')
        }
      } else if(this.route==='scheduled') {
        Text(r.body)
        Text(dateTime(r.send_at)+' · '+r.state).fontColor(MUTED)
        Row() {
          this.op(r,'send')
          this.op(r,'unschedule')
        }
      } else {
        Text(r.body)
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding({top:14,bottom:14})
    .border({width:{bottom:0.5},color:'#E3E3E5'})
  }
  build() {
    Column() {
      Header({title:titles[this.route]||'详情',back:()=>this.navigate('back',''),glyph:'↻',action:()=>this.reload()})
      if(this.issue) {
        Text(this.issue).fontColor('#AD4533').padding(12)
      }
      List() {
        if(this.route==='privacyChat'&&this.page) {
          ListItem() {
            Column({space:20}) {
              Row() {
                Text('接收陌生人私聊').layoutWeight(1)
                Toggle({type:ToggleType.Switch,isOn:this.page.allow_stranger_dm}).selectedColor(PINE)
                  .onChange((v:boolean)=>this.preference(v))
              }
              Text('已屏蔽用户   ›').onClick(()=>this.navigate('blocks',''))
              Text('举报记录   ›').onClick(()=>this.navigate('reportCases',''))
            }.alignItems(HorizontalAlign.Start).width('100%').padding(12)
          }
        }
        if(this.route==='briefing'&&this.page) {
          ListItem() { Column() { this.briefing(this.page) } }
        }
        if(this.route==='invites') {
          ListItem() {
            Column({space:10}) {
              Button('生成邀请链接').backgroundColor(PINE).onClick(()=>this.invite())
              if(this.generated) {
                Text('复制新链接').fontColor(PINE).onClick(()=>{
                  pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN,this.generated))
                    .then(()=>this.getUIContext().getPromptAction().showToast({message:'已复制'}))
                    .catch(()=>this.issue='复制失败')
                })
              }
            }
          }
        }
        ForEach(this.rows,(r:Entry)=>{
          ListItem() { Column() { this.row(r) } }
        },(r:Entry)=>JSON.stringify(r))
        if(!this.rows.length&&!this.loading&&this.route!=='privacyChat') {
          ListItem() { Text('暂无记录').padding(22).fontColor(MUTED) }
        }
        if(this.cursor) {
          ListItem() { Text('加载更多').fontColor(PINE).padding(18).onClick(()=>this.reload(true)) }
        }
        if(this.loading) {
          ListItem() { LoadingProgress().width(32).height(32).margin(20) }
        }
      }.width('100%').layoutWeight(1).padding({left:20,right:20})
    }.width('100%').height('100%').padding({top:44,bottom:20})
  }
}
