import { mountSocialBack, unmountSocialBack } from './SocialBack'
import { api } from '../core/Api'
import { refreshTabs } from '../core/Theme'
import { SymbolIcon, PAPER, CARD, PINE, MUTED, Navigate, Header, Meeting, Plan, uuid, encode, errorLabel, calendarDay, clock, planLocalTime } from './Common'
import { Landscape } from './Teams'
import { Drafts } from './Drafts'

interface PublishPlan { revision:number, visibility:string }

interface Place {
  id: string
  name: string
}
interface PlaceKey { id:string }
interface Catalog { destinations: PlaceKey[] }
interface Places { items: Place[] }
interface RouteItem { version_id: string; title: string }
interface RoutePage { items: RouteItem[]; next_cursor?: string }
class Draft {
  client_uuid?: string = uuid()
  revision?: number
  title: string = ''
  visibility: string = 'public'
  timezone: string = 'Asia/Shanghai'
  destination_id: string | null = null
  route_version_id: string | null = null
  min_people: number = 2
  max_people: number = 6
  currency: string = 'CNY'
  starts_at: string = ''
  meet_at: string = ''
  signup_ends_at: string | null = null
  ends_eta: string = ''
  intro: string = ''
  public_meet_area: string = ''
  equipment: string = ''
  requirements: string = ''
  transport_note: string = ''
  cancellation_note: string = ''
  meeting: Meeting = {}
  change_reason?: string

  constructor() {
    const start = new Date()
    start.setDate(start.getDate()+1)
    start.setHours(8,0,0,0)
    this.starts_at=start.toISOString()
    this.meet_at=new Date(start.getTime()-1800000).toISOString()
    this.signup_ends_at=this.meet_at
    this.ends_eta=new Date(start.getTime()+21600000).toISOString()
  }
}
function fromPlan(p: Plan): Draft {
  const d=new Draft()
  d.client_uuid=undefined
  d.revision=p.revision
  d.title=p.title
  d.visibility=p.visibility
  d.timezone=p.timezone
  d.destination_id=p.destination_id
  d.route_version_id=p.route_version_id
  d.min_people=p.min_people
  d.max_people=p.max_people
  d.starts_at=p.starts_at || d.starts_at
  d.meet_at=p.meet_at || d.meet_at
  d.signup_ends_at=p.signup_ends_at
  d.ends_eta=p.ends_eta || d.ends_eta
  d.intro=p.intro || ''
  d.public_meet_area=p.public_meet_area || ''
  d.equipment=p.equipment || ''
  d.requirements=p.requirements || ''
  d.transport_note=p.transport_note || ''
  d.cancellation_note=p.cancellation_note || ''
  d.meeting=p.meeting || {}
  d.currency=p.currency || 'CNY'
  return d
}

@Component
export struct PlanEditor {
  @Prop editing: boolean = false
  @Prop target: string = ''
  navigate: Navigate = () => {}
  @State form: Draft = new Draft()
  @State places: Place[] = []
  @State routes: RouteItem[] = []
  @State detail: boolean = false
  @State preview: boolean = false
  @State members: boolean = false
  @State restored: boolean = false
  private pageScroll: Scroller = new Scroller()
  @State picker: string = ''
  @State query: string = ''
  @State issue: string = ''
  @State working: boolean = false
  @State saved?: Plan = undefined
  @State ready: boolean = false
  private drafts: Drafts = new Drafts()
  private draftKey: string = ''
  private routeRequest: number = 0

  aboutToDisappear(): void { this.routeRequest++; unmountSocialBack(this.handleBack) }

  private handleBack = (): boolean => {
    if (!this.picker) {
      if (!this.preview) return false
      this.setPreview(false)
      return true
    }
    this.picker = ''
    this.query = ''
    return true
  }

  aboutToAppear(): void {
    mountSocialBack(this.handleBack)
    this.drafts.start(this.getUIContext().getHostContext())
    this.draftKey='plan/'+(this.editing?'edit/':'new/')+this.target
    this.init()
  }
  private async init(): Promise<void> {
    this.working=true
    try {
      if(this.editing) {
        this.saved=JSON.parse(await api.get('hiking/plans/'+this.target+'/')) as Plan
        this.form=fromPlan(this.saved)
        this.detail=true
      } else if(this.target) {
        this.form.destination_id=this.target.split(':')[0]
        this.form.route_version_id=this.target.split(':')[1] || null
      }
      const cached=this.drafts.get(this.draftKey)
      if(cached) {
        const previous=JSON.parse(cached) as Draft
        if(previous.revision===this.saved?.revision) {
          this.form=previous
          this.restored=true
        }
      }
      this.ready=true
      const catalog=JSON.parse(await api.get('hiking/spatial-catalog/?places_only=1')) as Catalog
      this.places=[]
      for(let start=0;start<catalog.destinations.length;start+=20) {
        const keys=catalog.destinations.slice(start,start+20).map((k:PlaceKey)=>k.id).join(',')
        const page=JSON.parse(await api.get('hiking/spatial-catalog/?destinations='+keys)) as Places
        this.places=this.places.concat(page.items)
      }
      await this.loadRoutes()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.working=false
    }
  }
  private async loadRoutes(): Promise<void> {
    const request=++this.routeRequest
    const id=this.form.destination_id
    this.routes=[]
    if(!id) return
    let cursor=''
    const seen=new Set<string>()
    try {
      do {
        seen.add(cursor)
        const page=JSON.parse(await api.get('hiking/destinations/'+id+'/routes/?purpose=planning'+
          (cursor?'&cursor='+encodeURIComponent(cursor):''))) as RoutePage
        if(this.routeRequest!==request || this.form.destination_id!==id) return
        this.routes=this.routes.concat(page.items)
        cursor=page.next_cursor || ''
      } while(cursor && !seen.has(cursor))
    } catch(e) {
      if(request===this.routeRequest)this.issue=errorLabel(e as Error)
    }
  }
  private place(): string {
    return this.places.find((p:Place)=>p.id===this.form.destination_id)?.name ||
      (this.form.destination_id===this.saved?.destination_id ? this.saved?.destination_name || '' : '')
  }
  private choosePlace(place:Place):void {
    if(this.form.destination_id===place.id) {
      this.handleBack()
      return
    }
    const meeting=this.form.meeting
    if(this.form.route_version_id || meeting.address || meeting.instructions || meeting.emergency_guidance ||
      meeting.lat!=null || meeting.lon!=null) {
      this.getUIContext().showAlertDialog({title:'更换目的地并清除所选线路？',
        message:'更换后将清除原集合点。请重新选择该目的地下的线路，并核对成员集合点。',
        primaryButton:{value:'取消',action:()=>{}},
        secondaryButton:{value:'更换目的地',action:()=>this.usePlace(place)}})
    } else this.usePlace(place)
  }
  private usePlace(place:Place):void {
    const previous=this.place()
    if(!this.form.title.trim() || this.form.title===previous.slice(0,56)+'徒步计划' ||
      this.form.title===previous.slice(0,48)+' Hiking Trip') {
      this.form.title=place.name.slice(0,56)+'徒步计划'
    }
    this.form.destination_id=place.id
    this.form.route_version_id=null
    // PATCH merges meeting fields. Send explicit clears for the previous location.
    this.form.meeting={lat:null,lon:null,address:'',instructions:'',emergency_guidance:''}
    this.handleBack()
    this.persist()
    this.loadRoutes()
  }
  private persist(): void {
    if(this.ready) this.drafts.save(this.draftKey,JSON.stringify(this.form))
  }
  private schedule(): string[] {
    return [this.form.meet_at,this.form.starts_at,this.form.ends_eta,this.form.signup_ends_at || this.form.meet_at]
  }
  private update(i:number,date:Date):void {
    const value=date.toISOString()
    if(i===0) this.form.meet_at=value
    if(i===1) this.form.starts_at=value
    if(i===2) this.form.ends_eta=value
    if(i===3) this.form.signup_ends_at=value
    this.persist()
  }
  private date(i:number):void {
    const d=new Date(this.schedule()[i<0?1:i])
    this.getUIContext().showDatePickerDialog({selected:d,start:new Date(),end:new Date(2100,11,31),
      onAccept:(v:DatePickerResult)=>{
        const next=new Date(v.year!,v.month!,v.day!,d.getHours(),d.getMinutes())
        if(i>=0) this.update(i,next)
        else {
          const delta=next.getTime()-d.getTime()
          this.schedule().forEach((s:string,j:number)=>this.update(j,new Date(Date.parse(s)+delta)))
        }
      }})
  }
  private time(i:number):void {
    const d=new Date(this.schedule()[i])
    this.getUIContext().showTimePickerDialog({selected:d,useMilitaryTime:true,onAccept:(v:TimePickerResult)=>{
      d.setHours(v.hour!,v.minute!,0,0)
      this.update(i,d)
    }})
  }
  private quick():boolean {
    return !this.editing && this.form.visibility!=='private'
  }
  private primaryTitle():string {
    if(this.quick()) return '发布队伍'
    if(!this.preview) return '预览计划'
    if(this.saved && this.saved.lifecycle!=='draft') return '确认保存变更'
    if(this.form.visibility==='private') return '保存私人计划'
    return this.form.visibility==='invite'?'创建邀请计划':'确认发布招募'
  }
  private setPreview(value:boolean):void {
    this.issue=''
    this.members=false
    this.pageScroll.scrollEdge(Edge.Top)
    this.preview=value
  }
  private async save(publish:boolean):Promise<void> {
    if(this.working || !this.ready) return
    if(publish && !this.form.destination_id) {
      this.query=''
      this.picker='place'
      return
    }
    this.working=true
    this.issue=''
    try {
      const d=JSON.parse(JSON.stringify(this.form)) as Draft
      if(!d.title.trim() && this.place()) d.title=this.place().slice(0,56)+'徒步计划'
      if(d.visibility==='private') {
        d.min_people=1
        d.max_people=1
        d.signup_ends_at=null
      } else if(!d.signup_ends_at) d.signup_ends_at=d.meet_at
      if(!Number.isInteger(d.min_people)||!Number.isInteger(d.max_people)||d.min_people<1 ||
        d.max_people<d.min_people || d.max_people>1000) throw new Error('请检查成行人数')
      if(publish|| (this.saved && this.saved.lifecycle!=='draft')) {
        if(!d.destination_id||d.title.trim().length<4) throw new Error('请选择目的地，队伍名称至少四个字')
        if(Date.parse(d.meet_at)>Date.parse(d.starts_at)||Date.parse(d.starts_at)>=Date.parse(d.ends_eta)||
          (d.signup_ends_at && Date.parse(d.signup_ends_at)>Date.parse(d.meet_at))) throw new Error('请核对报名、集合、出发和结束时间')
      }
      if(publish && !this.quick() && !this.preview) {
        this.setPreview(true)
        return
      }
      const response=this.saved ? await api.patch('hiking/plans/'+this.saved.id+'/',JSON.stringify(d),uuid()) :
        await api.post('hiking/plans/',JSON.stringify(d),d.client_uuid)
      const result=JSON.parse(response) as Plan
      this.saved=result
      this.form=fromPlan(result)
      this.drafts.save(this.draftKey,'')
      if(publish && result.lifecycle==='draft') {
        await api.post('hiking/plans/'+result.id+'/publish/',encode<PublishPlan>({revision:result.revision,visibility:d.visibility}),uuid())
      }
      refreshTabs()
      this.navigate('team',result.id)
    } catch(e) {
      this.issue=errorLabel(e as Error)
      this.detail=true
    } finally {
      this.working=false
    }
  }
  @Builder
  private input(label:string,value:string,change:(s:string)=>void) {
    TextInput({placeholder:label,text:value}).backgroundColor(CARD).height(48)
      .onChange((s:string)=>{change(s);this.persist()})
  }
  @Builder
  private more() {
    Column({space:8}) {
      this.input('队伍名称（自动生成）',this.form.title,(s:string)=>this.form.title=s)
      this.input('行程简介',this.form.intro,(s:string)=>this.form.intro=s)
      Text(this.routes.find((r:RouteItem)=>r.version_id===this.form.route_version_id)?.title || '选择线路（可选）')
        .fontColor(PINE).width('100%').padding(16).backgroundColor(CARD).borderRadius(20)
        .onClick(()=>{this.query='';this.picker='route'})
      ForEach(this.form.visibility==='private'?['集合','出发','预计结束']:['集合','出发','预计结束','报名截止'],(label:string,i:number)=>{
        Row({space:10}) {
          Text(label).layoutWeight(1).fontSize(14)
          Text(calendarDay(new Date(this.schedule()[i]))).fontSize(14).fontColor(PINE).onClick(()=>this.date(i))
          Text(clock(new Date(this.schedule()[i]))).fontColor(PINE).onClick(()=>this.time(i))
        }.padding(12).backgroundColor(CARD).borderRadius(20)
      })
      if(this.form.visibility!=='private') {
        Row() {
          Text('最少').fontSize(14)
          TextInput({text:String(this.form.min_people)}).type(InputType.Number).layoutWeight(1)
            .onChange((s:string)=>{this.form.min_people=Number(s);this.persist()})
          Text('最多').fontSize(14)
          TextInput({text:String(this.form.max_people)}).type(InputType.Number).layoutWeight(1)
            .onChange((s:string)=>{this.form.max_people=Number(s);this.persist()})
        }
      }
      this.input('公开集合区域',this.form.public_meet_area,(s:string)=>this.form.public_meet_area=s)
      this.input('集合点地址',this.form.meeting.address||'',(s:string)=>this.form.meeting.address=s)
      this.input('集合说明',this.form.meeting.instructions||'',(s:string)=>this.form.meeting.instructions=s)
      this.input('应急说明',this.form.meeting.emergency_guidance||'',(s:string)=>this.form.meeting.emergency_guidance=s)
      this.input('参与要求',this.form.requirements,(s:string)=>this.form.requirements=s)
      this.input('装备建议',this.form.equipment,(s:string)=>this.form.equipment=s)
      this.input('交通安排',this.form.transport_note,(s:string)=>this.form.transport_note=s)
      this.input('取消说明',this.form.cancellation_note,(s:string)=>this.form.cancellation_note=s)
      if(this.editing) {
        this.input('变更原因',this.form.change_reason||'',(s:string)=>this.form.change_reason=s)
      }
      if(!this.saved || this.saved.lifecycle==='draft') {
        Text('保存草稿').fontColor(PINE).padding(12).onClick(()=>this.save(false))
      }
    }
  }
  @Builder
  private previewLine(label:string,value:string) {
    if(value) {
      Row({space:12}) {
        Text(label).fontColor(MUTED).fontSize(14)
        Text(value).layoutWeight(1).textAlign(TextAlign.End).fontSize(15).fontColor(PINE)
      }.width('100%').padding({top:7,bottom:7})
    }
  }
  @Builder
  private review() {
    if(this.form.visibility!=='private') {
      Row() {
        ForEach(['访客','通过后成员'],(name:string,i:number)=>{
          Text(name).layoutWeight(1).height(30).fontSize(14).textAlign(TextAlign.Center)
            .backgroundColor(this.members===(i===1)?Color.White:Color.Transparent).borderRadius(16)
            .onClick(()=>this.members=i===1)
        })
      }.padding(2).borderRadius(18).backgroundColor('#12000000').width('100%')
    }
    Column() {
      Text(this.form.title.trim()||this.place().slice(0,56)+'徒步计划').fontSize(21).fontWeight(FontWeight.Bold)
        .fontColor(PINE).width('100%').margin({bottom:8})
      this.previewLine('目的地',this.place())
      this.previewLine('徒步线路',this.routes.find((r:RouteItem)=>r.version_id===this.form.route_version_id)?.title||'')
      this.previewLine('当地时区',this.form.timezone)
      this.previewLine('出发',planLocalTime(this.form.starts_at,this.form.timezone))
      this.previewLine('集合',planLocalTime(this.form.meet_at,this.form.timezone))
      this.previewLine('预计结束',planLocalTime(this.form.ends_eta,this.form.timezone))
      if(this.form.visibility!=='private') {
        this.previewLine('集合区域',this.form.public_meet_area)
        this.previewLine('人数',this.form.min_people+'–'+this.form.max_people+' 人')
        this.previewLine('报名截止',planLocalTime(this.form.signup_ends_at||this.form.meet_at,this.form.timezone))
      }
      this.previewLine('行程简介',this.form.intro)
      this.previewLine('报名要求',this.form.requirements)
      this.previewLine('装备与补给',this.form.equipment)
    }.width('100%').padding(18).backgroundColor(CARD).borderRadius(24)
    if(this.members || this.form.visibility==='private') {
      Column() {
        this.previewLine('集合点',this.form.meeting.address||'待设置')
        if(this.form.meeting.lat!=null && this.form.meeting.lon!=null) {
          this.previewLine('坐标',this.form.meeting.lat.toFixed(5)+', '+this.form.meeting.lon.toFixed(5))
        }
        this.previewLine('集合说明',this.form.meeting.instructions||'')
        this.previewLine('应急说明',this.form.meeting.emergency_guidance||'')
      }.width('100%').padding(18).backgroundColor(CARD).borderRadius(24)
    }
    if(this.saved && this.saved.lifecycle!=='draft' &&
      (this.saved.starts_at!==this.form.starts_at || this.saved.route_version_id!==this.form.route_version_id)) {
      Column() {
        this.previewLine('原出发时间',planLocalTime(this.saved.starts_at,this.saved.timezone))
        this.previewLine('原线路',this.saved.route_title)
        Text('成员将在「我的计划」收到重新确认安排的提示。').fontColor(MUTED).fontSize(14)
      }.width('100%').padding(18).backgroundColor(CARD).borderRadius(24)
    }
  }
  @Builder
  private selection() {
    Header({title:this.picker==='route'?'选择线路':'选择目的地',back:()=>this.handleBack()})
    Search({placeholder:'搜索',value:this.query}).width('92%').onChange((s:string)=>this.query=s)
    List() {
      if(this.picker==='route') {
        ListItem() {
          Text('暂不选择').width('100%').padding(16).onClick(()=>{this.form.route_version_id=null;this.picker='';this.persist()})
        }
        ForEach(this.routes.filter((r:RouteItem)=>r.title.includes(this.query)),(r:RouteItem)=>{
          ListItem() {
            Text(r.title).width('100%').padding(16).onClick(()=>{this.form.route_version_id=r.version_id;this.picker='';this.persist()})
          }
        })
      } else {
        ForEach(this.places.filter((p:Place)=>p.name.includes(this.query)),(p:Place)=>{
          ListItem() {
            Text(p.name).width('100%').padding(16).onClick(()=>this.choosePlace(p))
          }
        })
      }
    }.layoutWeight(1).width('100%')
  }
  build() {
    Stack({alignContent:Alignment.Bottom}) {
    Column() {
      if(this.picker) {
        this.selection()
      } else {
        Header({title:this.editing?'编辑计划':this.quick()?'发起队伍':'发起计划',backLabel:'×',back:()=>this.navigate('back','')})
        if(this.issue) {
          Text(this.issue).fontColor('#BC4E39').padding(10)
        }
        Scroll(this.pageScroll) {
          Column({space:8}) {
            if(!this.quick()) {
              Row({space:5}) {
                Row().layoutWeight(1).height(4).backgroundColor(PINE).borderRadius(2)
                Row().layoutWeight(1).height(4).backgroundColor(this.preview?PINE:'#DCE8D9').borderRadius(2)
              }
              Row() {
                Text(this.preview?'发布预览':'行程安排').fontSize(25).fontWeight(FontWeight.Bold).layoutWeight(1)
                Text(this.preview?'2 / 2':'1 / 2').fontSize(15).fontColor(PINE)
              }.padding({top:6,bottom:12})
            } else if(!this.form.destination_id) {
              Column() { Landscape() }.width('57%').margin({top:30,bottom:18})
            }
            if(this.restored) {
              Text('已恢复本机草稿').width('100%').fontSize(13).fontColor(MUTED)
            }
            if(this.preview) {
              this.review()
            } else {
              Column() {
                Row({space:16}) {
                  Stack() { SymbolIcon({symbol:'pin',tint:'#1C3D2F',side:25,pen:2.2}) }.width(44).height(44).backgroundColor('#E1EADC').borderRadius(14)
                  Text(this.place()||'选择目的地').fontWeight(FontWeight.Bold).fontColor('#1C3D2F').layoutWeight(1)
                  SymbolIcon({symbol:'chevron',side:15,tint:MUTED})
                }.height(74).onClick(()=>{this.query='';this.picker='place'})
                Divider().color('#16000000').margin({left:60})
                Row({space:12}) {
                  SymbolIcon({symbol:'calendar',tint:'#1C3D2F',side:23})
                  Text('出发日期').layoutWeight(1).fontColor('#1C3D2F')
                  Text(calendarDay(new Date(this.form.starts_at))).fontColor('#1C3D2F')
                    .fontSize(16).backgroundColor('#E1EADC').padding({left:12,right:12,top:6,bottom:6}).borderRadius(19)
                }.height(58).onClick(()=>this.date(-1))
              }.padding({left:18,right:18}).backgroundColor(CARD).borderRadius(26)
              Text(clock(new Date(this.form.meet_at),false)+' 集合 · '+clock(new Date(this.form.starts_at),false)+
                ' 出发 · 最多 '+(this.form.visibility==='private'?1:this.form.max_people)+' 人').fontSize(13).fontColor(MUTED).width('90%')
              Row() {
                Text('补充信息（选填）').layoutWeight(1).fontSize(16)
                SymbolIcon({symbol:'chevron',side:15}).rotate({angle:this.detail?90:0})
              }.height(49).padding({left:18,right:18}).backgroundColor(CARD).borderRadius(26).margin({top:12}).onClick(()=>{
                this.getUIContext().animateTo({duration:215,curve:Curve.EaseInOut},()=>{this.detail=!this.detail})
              })
              if(this.detail) {
                this.more()
              }
            }
          }.padding(16)
        }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
        Row({space:18}) {
          if(this.preview) {
            Button('上一步').fontColor(PINE).backgroundColor('#E1EADC').enabled(!this.working).onClick(()=>this.setPreview(false))
          } else {
            Row({space:4}) {
              Text(this.form.visibility==='public'?'公开招募':this.form.visibility==='private'?'仅自己':'仅邀请')
                .fontSize(16).fontColor('#1C3D2F')
              SymbolIcon({symbol:'switch',side:16,tint:'#1C3D2F'})
            }.height(44).bindMenu([
                {value:'公开招募',action:()=>{this.form.visibility='public';this.persist()}},
                {value:'仅邀请',action:()=>{this.form.visibility='invite';this.persist()}},
                {value:'仅自己',action:()=>{this.form.visibility='private';this.persist()}}
              ])
          }
          Button(this.primaryTitle()).id('hiking.plan.editorPrimary').backgroundColor('#1C3D2F')
            .layoutWeight(1).height(42).enabled(!this.working && this.ready).onClick(()=>this.save(true))
        }.padding({left:20,right:16,top:10,bottom:35}).backgroundColor(CARD).width('100%')
      }
    }.padding({top:5}).width('100%').height('93%').backgroundColor(PAPER)
      .borderRadius({topLeft:34,topRight:34}).clip(true).transition(TransitionEffect.move(TransitionEdge.BOTTOM))
    }.height('100%').width('100%').backgroundColor('#CECECE')
  }
}
