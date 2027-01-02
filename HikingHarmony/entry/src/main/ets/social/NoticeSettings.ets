import { mountSocialBack, unmountSocialBack } from './SocialBack'
import { common } from '@kit.AbilityKit'
import { i18n } from '@kit.LocalizationKit'
import { notificationManager } from '@kit.NotificationKit'
import { preferences } from '@kit.ArkData'
import { api } from '../core/Api'
import { SymbolIcon, Header, Navigate, PINE, MUTED, stamp, two, errorLabel, encode, uuid } from './Common'

interface PreferenceChange { changes:Record<string,Object> }
interface NoticeConsent { granted:boolean, copy_rev:string, source:string, expected_rev:string }
interface RoomPreference { mode:string, expected_rev:string, membership_epoch:string }

interface Quiet {
  enabled: boolean
  start: string
  end: string
  zone: string
}
interface Values {
  badge_enabled: boolean
  push_enabled: boolean
  sound: boolean
  preview: string
  in_app_banner: boolean
  in_app_detail: boolean
  in_app_sound: boolean
  in_app_haptic: boolean
  topics: Record<string,boolean>
  quiet: Quiet
  consent_topics: string[]
  consent_revisions: Record<string,string>
}
interface Snapshot {
  revision: string
  values: Values
}
interface Device {
  alias: string
  last_seen: string
  enabled: boolean
  device_ref: string
  revision: string
}
interface Devices { items: Device[] }
interface PolicyValue { mode: string }
interface Policy {
  revision: string
  explanation: string
  membership_epoch: string
  values: PolicyValue
}
const path='notifications/preferences/'
const names: Record<string,string> = {'account':'消息通知','quiet':'免打扰时段','topics':'分类提醒',
  'devices':'设备与推送自检','zones':'时区'}
const topics:Record<string,string> = {'chat':'私聊','team':'队伍群','requests':'陌生人消息','place':'已订阅地点群',
  'trip':'行程与同行','social':'社交互动','system':'服务公告'}
const modes:Record<string,string> = {'inherit':'跟随账号设置','all':'全部消息','mentions':'仅提醒提到我','mute':'消息免打扰'}
const separator='#E5E6E7'

@Component
export struct NoticeSettings {
  navigate: Navigate = () => {}
  @State section: string = 'account'
  @State state?: Snapshot = undefined
  @State devices: Device[] = []
  @State busy: boolean = false
  @State issue: string = ''
  @State allowed: boolean = false
  @State asked: boolean = false
  @State inspected: boolean = false
  @State inspectionFailed:boolean = false
  @State quiet: Quiet = {enabled:false,start:'22:00',end:'07:00',zone:'Asia/Shanghai'}
  @State zones: string[] = []
  @State query: string = ''
  @StorageProp('hikingForeground') @Watch('resume') foreground:boolean = true
  private prefs?: preferences.Preferences
  private resume():void {
    if (this.foreground) this.inspect()
  }

  aboutToDisappear(): void { unmountSocialBack(this.handleBack) }

  private handleBack = (): boolean => {
    if (this.section === 'account') return false
    this.query = ''
    this.issue = ''
    this.section = this.section === 'zones' ? 'quiet' : 'account'
    return true
  }

  aboutToAppear(): void {
    mountSocialBack(this.handleBack)
    this.inspect()
    this.fetch()
  }

  private async inspect(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext()
      if (context) {
        this.prefs=preferences.getPreferencesSync(context,{name:'notice_permission'})
        this.asked=this.prefs?.getSync('asked',false) as boolean
      }
      this.allowed = await notificationManager.isNotificationEnabled()
      this.inspectionFailed = false
      this.inspected = true
    } catch (_) {
      this.inspectionFailed = true
      this.issue='无法读取系统通知权限，请在设备设置中检查'
    }
  }

  private async permission():Promise<void> {
    try {
      const host=this.getUIContext().getHostContext() as common.UIAbilityContext
      if (!this.allowed && !this.asked) {
        this.asked=true
        this.prefs?.putSync('asked',true)
        await this.prefs?.flush()
        await notificationManager.requestEnableNotification(host)
      } else {
        await notificationManager.openNotificationSettings(host)
      }
      this.issue=''
    } catch (_) {
      this.issue='可在系统设置中调整通知权限'
    } finally {
      this.inspect()
    }
  }
  private async fetch():Promise<void> {
    if (!api.token || api.guest) return
    this.busy=true
    try {
      this.state=JSON.parse(await api.get(path)) as Snapshot
      this.quiet=JSON.parse(JSON.stringify(this.state.values.quiet)) as Quiet
      if(this.section==='devices') {
        this.devices=(JSON.parse(await api.get('notifications/devices/')) as Devices).items
      }
      this.issue=''
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }
  private async save(key:string,value:Object):Promise<void> {
    if(this.busy || !this.state) return
    this.busy=true
    try {
      const changes:Record<string,Object> = {}
      changes[key]=value
      this.state=JSON.parse(await api.patch(path,encode<PreferenceChange>({changes:changes}),uuid(),'"'+this.state.revision+'"')) as Snapshot
      if(key==='quiet') this.section='account'
      this.issue=''
    } catch(e) {
      const message=errorLabel(e as Error)
      await this.fetch()
      this.issue=message
    } finally {
      this.busy=false
    }
  }
  private async consent(key:string, granted:boolean):Promise<void> {
    if(!this.state||this.busy) return
    this.busy=true
    try {
      await api.put('notifications/consents/'+key+'/',encode<NoticeConsent>({granted:granted,copy_rev:'1',
        source:'harmonyos.settings',expected_rev:this.state.values.consent_revisions[key]}),uuid())
      await this.fetch()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }
  private async disable(device:Device):Promise<void> {
    if(this.busy) return
    this.busy=true
    try {
      await api.delete('notifications/devices/'+device.device_ref+'/','',uuid(),'"'+device.revision+'"')
      await this.fetch()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }
  private change(key:string,on:boolean):void {
    if(key==='quietSwitch') this.quiet.enabled=on
    else if(key==='preview') this.save(key,on?'type':'generic')
    else if(['campaign','route'].includes(key)) this.consent(key,on)
    else if(topics[key]) {
      const selected:Record<string,boolean> = {}
      selected[key]=on
      this.save('topics',selected)
    } else this.save(key,on)
  }
  private time(start:boolean):void {
    const parts=(start?this.quiet.start:this.quiet.end).split(':')
    const current=new Date()
    current.setHours(Number(parts[0]),Number(parts[1]),0,0)
    this.getUIContext().showTimePickerDialog({selected:current,useMilitaryTime:true,onAccept:(t:TimePickerResult)=>{
      const value=two(t.hour!)+':'+two(t.minute!)
      if(start) this.quiet.start=value
      else this.quiet.end=value
    }})
  }
  private go(target:string):void {
    if(target==='permission') this.permission()
    else if(target==='start'||target==='end') this.time(target==='start')
    else if(target==='login'||target==='noticeCenter') this.navigate(target,'')
    else {
      if(target==='zones') {
        this.query=''
        this.zones=i18n.TimeZone.getAvailableIDs().sort()
      }
      if(target==='quiet'&&this.state) this.quiet=JSON.parse(JSON.stringify(this.state.values.quiet)) as Quiet
      this.section=target
      if(target==='devices') this.fetch()
    }
  }
  @Builder
  private heading(s:string) {
    Text(s).width('100%').fontSize(15).fontWeight(FontWeight.Medium).fontColor(MUTED)
      .padding({left:20,top:s==='本机'?10:29,bottom:8})
  }
  @Builder
  private footer(s:string) {
    Text(s).fontSize(12).fontColor(MUTED).lineHeight(15).width('100%').padding({left:20,right:20,top:8})
  }
  @Builder
  private link(label:string,target:string,value:string='',icon:string='') {
    Row({space:12}) {
      if(icon) {
        SymbolIcon({symbol:icon,tint:PINE,side:22,pen:1.7})
      }
      Text(target === 'permission' && !icon ? (!this.asked && !this.allowed ? '开启通知' : '前往系统设置') : label).fontSize(16).layoutWeight(1).fontColor(['permission','login'].includes(target)&&!icon ? PINE : '#151515')
      if(target === 'permission' && icon) {
        Text(this.inspectionFailed?'暂不可用':!this.inspected?'正在检查':this.allowed?'已开启':this.asked?'已关闭':'未询问')
          .fontColor(MUTED).fontSize(15)
      } else if(value) {
        Text(value).fontColor(MUTED).fontSize(15)
      }
      if(!['permission','login'].includes(target)) {
        SymbolIcon({symbol:'chevron',tint:'#BBBBBE',side:14,pen:1.8})
      }
    }.height(49).width('100%').onClick(()=>this.go(target))
  }
  @Builder
  private toggle(label:string,key:string,on:boolean) {
    Row() {
      Text(label).layoutWeight(1).fontSize(16)
      Toggle({type:ToggleType.Switch,isOn:on}).selectedColor('#00633D').width(58).height(26)
        .enabled(!this.busy).onChange((v:boolean)=>{if(v!==on)this.change(key,v)})
    }.height(48).width('100%')
  }
  @Builder
  private deviceBlock() {
    this.heading('本机')
    Column() {
      this.link('系统通知','permission','','bell')
      if(api.token && !api.guest) {
        Divider().color(separator)
        this.link('开启通知','permission')
        if(this.allowed && this.state) {
          Divider().color(separator)
          this.toggle('桌面角标','badge_enabled',this.state.values.badge_enabled)
        }
        if(this.section==='account') {
          Divider().color(separator)
          this.link('设备与推送自检','devices','','device')
        }
      }
    }.padding({left:20,right:20}).width('100%').backgroundColor(Color.White).borderRadius(26)
    if(api.token && !api.guest) {
      this.footer('系统通知关闭后，仍可在消息页查看通知。桌面角标只统计主列表未静音的消息。')
    } else {
      this.heading('账号提醒需登录')
      Column() { this.link('登录','login') }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
      this.footer('未登录时不会订阅账号消息。')
    }
  }
  @Builder
  private account(v:Values) {
    this.heading('账号提醒')
    Column() {
      this.toggle('接收推送通知','push_enabled',v.push_enabled)
      Divider().color(separator)
      this.link('分类提醒','topics','','topics')
      Divider().color(separator)
      this.link('免打扰时段','quiet',v.quiet.enabled?'开启':'关闭','moon')
      Divider().color(separator)
      this.toggle('允许通知声音','sound',v.sound)
    }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
    this.footer('声音最终由系统决定。单个会话可在聊天详情中单独设置。')
    this.heading('应用内提醒')
    Column() {
      this.toggle('横幅','in_app_banner',v.in_app_banner)
      Divider().color(separator)
      this.toggle('声音','in_app_sound',v.in_app_sound)
      Divider().color(separator)
      this.toggle('触感','in_app_haptic',v.in_app_haptic)
    }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
    this.heading('隐私')
    Column() {
      this.toggle('锁屏显示类型','preview',v.preview==='type')
      Divider().color(separator)
      this.toggle('应用内显示类型','in_app_detail',v.in_app_detail)
    }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
    this.heading('自选订阅')
    Column() {
      this.toggle('活动通知','campaign',v.consent_topics.includes('campaign'))
      Divider().color(separator)
      this.toggle('路线推荐','route',v.consent_topics.includes('route'))
    }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
    this.footer('开启即同意接收对应推荐，按本地时间 09:00–20:00 发送。每天最多 1 条，7 天最多 2 条。可随时关闭。')
    Column() {this.link('查看通知中心','noticeCenter')}.padding({left:20,right:20})
      .backgroundColor(Color.White).borderRadius(26).margin({top:22})
  }
  @Builder
  private quietPage() {
    this.heading('免打扰时段')
    Column() {
      this.toggle('开启免打扰','quietSwitch',this.quiet.enabled)
      Divider().color(separator)
      this.link('开始','start',this.quiet.start)
      Divider().color(separator)
      this.link('结束','end',this.quiet.end)
      Divider().color(separator)
      this.link('时区','zones',this.quiet.zone)
    }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
    this.footer(this.quiet.start===this.quiet.end?'开始与结束时间不能相同':'从 '+this.quiet.start+' 至'+
      (this.quiet.start>this.quiet.end?'次日 ':'当日 ')+this.quiet.end+' 仅保留站内记录，不补发提醒。')
    Button('保存').width('100%').height(48).backgroundColor(PINE).margin({top:28})
      .enabled(!this.busy&&this.quiet.start!==this.quiet.end).onClick(()=>this.save('quiet',this.quiet))
  }
  build() {
    Column() {
      Header({title:names[this.section],back:()=>{
        if (!this.handleBack()) this.navigate('back','')
      }})
      if(this.issue) {
        Text(this.issue+' · 重试').padding(12).fontColor('#A44031').onClick(()=>{this.fetch();this.inspect()})
      }
      if(this.section==='zones') {
        Search({placeholder:'搜索时区',value:this.query}).width('92%').onChange((s:string)=>this.query=s)
        List() {
          ForEach(this.zones.filter((s:string)=>s.toLowerCase().includes(this.query.trim().toLowerCase())),(s:string)=>{
            ListItem() { Text(s).width('100%').padding(15).onClick(()=>{this.quiet.zone=s;this.handleBack()}) }
          })
        }.layoutWeight(1).width('100%')
      } else {
        Scroll() {
          Column() {
            if(this.section==='account'||this.section==='devices') {
              this.deviceBlock()
            }
            if(this.section==='account'&&this.state) {
              this.account(this.state.values)
            } else if(this.section==='quiet') {
              this.quietPage()
            } else if(this.section==='topics'&&this.state) {
              this.heading('分类提醒')
              Column() {
                ForEach(Object.keys(topics),(k:string)=>{
                  this.toggle(topics[k],k,this.state?.values.topics[k]||false)
                },(k:string)=>k+'/'+String(this.state?.values.topics[k]))
              }.padding({left:20,right:20}).backgroundColor(Color.White).borderRadius(26)
              this.footer(this.state.values.push_enabled?'群聊静音不影响行程变更和集合提醒。':'账号推送已关闭，分类选择将保留，重新开启后生效。')
            } else if(this.section==='devices') {
              this.heading('已登记的设备')
              Column() {
                if(!this.devices.length) { Text('暂无设备').padding(20) }
                ForEach(this.devices,(d:Device)=>{
                  Row() {
                    Column({space:4}) {
                      Text(d.alias).fontWeight(FontWeight.Medium)
                      Text((d.enabled?'已开启':'已关闭')+' · '+stamp(d.last_seen)).fontSize(13).fontColor(MUTED)
                    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                    if(d.enabled) {
                      Text('停用').fontColor('#C24732').onClick(()=>this.getUIContext().showAlertDialog({
                        title:'停用此设备的推送？',message:d.alias,primaryButton:{value:'取消',action:()=>{}},
                        secondaryButton:{value:'停用',action:()=>this.disable(d)}}))
                    }
                  }.padding(12)
                })
              }.width('100%').padding({left:12,right:12}).backgroundColor(Color.White).borderRadius(26)
              this.footer('当前鸿蒙测试包未登记外部推送通道。账号通知仍可在消息页查看。')
            }
          }.padding({left:14,right:14,bottom:44}).width('100%')
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      }
    }.padding({top:48}).width('100%').height('100%').backgroundColor('#F0F5F3')
  }
}

@Component
export struct RoomPolicy {
  @Prop roomId:string=''
  navigate: Navigate = () => {}
  @State current?:Policy=undefined
  @State error:string=''
  @State direct:boolean=false
  @State busy:boolean=false
  aboutToAppear():void {
    this.load()
  }
  private async load(mode:string=''):Promise<void>{
    if(this.busy)return
    this.busy=true
    try {
      const id=this.roomId.split(':')[0]
      this.direct=this.roomId.split(':')[1]==='direct'
      if(mode&&this.current) await api.put('notifications/rooms/'+id+'/policy/',
        encode<RoomPreference>({mode:mode,expected_rev:this.current.revision,membership_epoch:this.current.membership_epoch}),uuid())
      this.current=JSON.parse(await api.get(path+'?scope=room&scope_id='+id)) as Policy
      this.error=''
    } catch(e){
      this.error=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }
  build(){
    Column(){
      Header({title:'消息通知',back:()=>this.navigate('back','')})
      if(this.error){Text(this.error+' · 重试').fontColor('#B74431').onClick(()=>this.load())}
      Column(){
        ForEach(Object.keys(modes),(key:string)=>{
          if(key!=='mentions'||!this.direct){
            Row(){
              Text(modes[key]).layoutWeight(1)
              if(this.current?.values.mode===key){Text('✓').fontColor(PINE)}
            }.height(54).enabled(!this.busy).onClick(()=>this.load(key))
          }
        })
      }.padding({left:18,right:18}).backgroundColor(Color.White).borderRadius(24).width('92%')
      Text(this.current?.explanation || '').fontColor(MUTED).padding(16)
      Text('账号提醒 ›').fontColor(PINE).onClick(()=>this.navigate('notification',''))
    }.padding({top:44}).width('100%').height('100%').backgroundColor('#F0F5F3')
  }
}
