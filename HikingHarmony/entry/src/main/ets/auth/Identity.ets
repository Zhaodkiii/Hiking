import { pasteboard } from '@kit.BasicServicesKit'
import { SymbolIcon, Header } from '../social/Common'
import { Portrait } from '../profile/Portrait'
import { thumbnails } from '../profile/Character'
import { api } from '../core/Api'
import { BUNDLE } from '../core/Protocol'
import { PINE, MUTE, MIST, Navigate } from '../core/Theme'
import { session } from '../recording/Session'

interface LoginChannel { provider:string, masked_value:string, bound:boolean }
interface Identities { identities:LoginChannel[] }
interface Challenge { otp_id:string, verification_ticket:string }
interface Removal { state:string, deactivation_id:number }
interface Data { profile:Name }
interface Appearance { style:number }
interface Name { nickname:string, avatar_url?:string, avatar_look?:Appearance }

let returnAction:(()=>boolean)|undefined
export function identityBack():boolean { return returnAction ? returnAction() : false }

@Component
export struct Identity {
  navigate:Navigate = () => {}
  @State rows:LoginChannel[] = []
  @State nickname:string = ''
  @State selected:string = ''
  @State provider:string = ''
  @State target:string = ''
  @State ticket:string = ''
  @State code:string = ''
  @State otp:string = ''
  @State hours:number = 24
  @State advanced:boolean = false
  @State immediate:boolean = true
  @State anonymize:boolean = true
  @State deleteRelated:boolean = true
  @State retention:number = 30
  @State reason:string = ''
  @State photoUrl:string = ''
  @State lookIndex:number = 0
  @State copied:boolean = false
  @State cooldown:number = 0
  private copyTimer:number = -1
  private countdown:number = -1
  @State pending:number = 0
  @State error:string = ''
  @State busy:boolean = false
  private bundle:string = BUNDLE

  aboutToAppear():void {
    returnAction = () => {
      if (this.busy) return true
      if (!this.selected) return false
      this.reset()
      return true
    }
    this.load()
  }
  aboutToDisappear():void {
    returnAction = undefined
    clearTimeout(this.copyTimer)
    clearInterval(this.countdown)
  }
  private countdownStart():void {
    clearInterval(this.countdown)
    const end = Date.now()+60000
    this.cooldown = 60
    this.countdown = setInterval(() => {
      this.cooldown = Math.max(0,Math.ceil((end-Date.now())/1000))
      if (!this.cooldown) clearInterval(this.countdown)
    },1000)
  }
  private signedAt(year:boolean=false):string {
    if (!api.signedInAt) return '—'
    const d = new Date(api.signedInAt)
    return (year ? d.getFullYear()+'年' : '')+(d.getMonth()+1)+'月'+d.getDate()+'日 '+
      String(d.getHours()).padStart(2,'0')+':'+String(d.getMinutes()).padStart(2,'0')
  }
  private async copyId():Promise<void> {
    if (!api.userId) return
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN,api.userId))
      this.copied = true
      clearTimeout(this.copyTimer)
      this.copyTimer = setTimeout(() => { this.copied = false },2000)
    } catch (_) { this.error = '复制失败，请重试' }
  }
  private reset():void {
    clearInterval(this.countdown)
    this.cooldown = 0
    this.reason = ''
    this.hours = 24
    this.advanced = false
    this.immediate = true
    this.anonymize = true
    this.deleteRelated = true
    this.retention = 30
    this.target = ''
    this.code = ''
    this.ticket = ''
    this.otp = ''
    this.selected = ''
    this.error = ''
  }
  private async load():Promise<void> {
    this.busy = true
    this.error = ''
    this.nickname = api.displayName || '—'
    try {
      const data = JSON.parse(await api.get('accounts/identities/?bundle_id='+this.bundle)) as Identities
      this.rows = data.identities.filter((ch:LoginChannel) => ['phone','email','apple'].includes(ch.provider))
        .sort((a:LoginChannel,b:LoginChannel) => Number(b.provider === 'apple')-Number(a.provider === 'apple'))
      this.provider = this.rows.find((ch:LoginChannel) => ch.bound && ch.provider !== 'apple')?.provider ?? ''
      try {
        const profile = (JSON.parse(await api.get('hiking/me/profile/')) as Data).profile
        this.nickname = api.displayName || profile.nickname || '—'
        this.photoUrl = profile.avatar_url || ''
        this.lookIndex = profile.avatar_look?.style || 0
      } catch (_) { /* Account details remain available from the authenticated session. */ }
      const status = JSON.parse(await api.get('deactivation/')) as Removal
      this.pending = ['pending','requested','scheduled'].includes(status.state) ? status.deactivation_id : 0
    } catch (e) { this.error = (e as Error).message }
    finally { this.busy = false }
  }
  private actionChange():boolean {
    return this.rows.some((ch:LoginChannel) => ch.bound && ch.provider === this.selected)
  }
  private async verify():Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try {
      const removal = this.selected === 'delete'
      const change = this.actionChange()
      const purpose = change ? 'change_identity' : 'bind_identity'
      const source = removal ? this.provider : this.selected
      const body:Record<string,Object> = {'bundle_id':this.bundle,'device_id':api.deviceId}
      if (!this.ticket && !removal) {
        body['purpose'] = purpose
        body['provider'] = this.provider
        if (this.otp) {
          body['otp_id'] = this.otp
          body['code'] = this.code
        }
        const step = this.otp ? 'verify' : 'request'
        const proof = JSON.parse(await api.post('accounts/identity-verification/'+step+'/',JSON.stringify(body))) as Challenge
        this.ticket = proof.verification_ticket || ''
        this.otp = this.ticket ? '' : proof.otp_id
        if (this.ticket) {
          clearInterval(this.countdown)
          this.cooldown = 0
        } else this.countdownStart()
        this.code = ''
        return
      }
      if (!this.otp) {
        body[source === 'phone' ? 'phone_number' : 'email'] = this.target.trim()
        if (source === 'phone') body['user_id'] = Number(api.userId)
        body['scene'] = removal ? (source === 'phone' ? 'account_deactivation' : 'login') :
          (change ? 'identity_change' : 'identity_bind')
        this.otp = (JSON.parse(await api.post('otp/'+source+'/request/',JSON.stringify(body))) as Challenge).otp_id
        this.countdownStart()
        return
      }
      if (removal) {
        const proof:Record<string,string> = {'type':source,'code':this.code,'otp_id':this.otp}
        await api.post('deactivation/',JSON.stringify({
          immediate_deactivation:this.immediate,countdown_hours:this.hours,data_retention_days:this.retention,
          anonymize_personal_data:this.anonymize,delete_related_data:this.deleteRelated,reason:this.reason.trim(),verification:proof
        }))
      } else {
        body['verification_ticket'] = this.ticket
        body['provider'] = this.selected
        const prefix = change ? 'new_' : ''
        body[prefix+'target'] = this.target.trim()
        body[prefix+'otp_id'] = this.otp
        body[prefix+'code'] = this.code
        await api.post('accounts/identities/'+(change ? 'change' : 'bind')+'/',JSON.stringify(body))
      }
      this.reset()
      await this.load()
    } catch (e) { this.code = ''; this.error = (e as Error).message }
    finally { this.busy = false }
  }
  private async cancelRequest():Promise<void> {
    try {
      await api.delete('deactivation/?deactivation_id='+this.pending)
      await this.load()
    } catch (e) { this.error = (e as Error).message }
  }
  private async logout():Promise<void> {
    if (session.active) session.pause()
    try { await api.logout() }
    catch (e) {
      if (api.token) { this.error = '退出失败，请重试'; return }
      this.getUIContext().getPromptAction().showToast({message:'本地已退出，未能通知服务器'})
    }
    this.navigate('signedOut','')
  }
  private label(kind:string):string {
    return kind === 'phone' ? '手机号' : kind === 'apple' ? 'Apple 登录' : '邮箱登录'
  }
  @Builder
  section(label:string) {
    Text(label).fontSize(15).fontColor(MUTE).fontWeight(FontWeight.Medium).padding({left:20,top:23,bottom:8})
  }
  @Builder
  separator() {
    Divider().color('#18000000').margin({left:56}).width('84%')
  }
  @Builder
  entry(icon:string,name:string,value:string,extra:string='') {
    Row({space:11}) {
      SymbolIcon({symbol:icon,tint:PINE,side:22,pen:1.65})
      Text(name).layoutWeight(1).fontSize(16)
      Text(value).fontColor(MUTE).fontSize(15).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
        .constraintSize({maxWidth:'53%'})
      if (extra==='copy') {
        SymbolIcon({symbol:this.copied ? 'done':'copy',tint:this.copied ? PINE : MUTE,side:18})
      } else if (extra) {
        Text('›').fontSize(23).fontColor('#BABABC')
      }
    }.height(48).width('100%').padding({left:17,right:16})
  }
  @Builder
  details() {
    Portrait({photoUrl:$photoUrl,fallback:thumbnails[this.lookIndex] ?? thumbnails[0]})
    this.section('账号信息')
    Column() {
      this.entry('person','昵称',this.nickname)
      ForEach(this.rows.filter((ch:LoginChannel) => ch.bound),(ch:LoginChannel) => {
        this.separator()
        this.entry(ch.provider==='phone' ? 'phone' : 'mail',this.label(ch.provider),ch.masked_value||'已绑定')
      })
      this.separator()
      this.entry('account','登录方式',api.method)
      this.separator()
      this.entry('clock','登录时间',this.signedAt(true))
    }.backgroundColor(Color.White).borderRadius(26)
  }
  @Builder
  listView() {
    Text('账号信息').fontSize(15).fontColor(MUTE).fontWeight(FontWeight.Medium).padding({left:20,top:9,bottom:8})
    Column() {
      Row() { this.entry('person','昵称',this.nickname,'more') }.onClick(() => this.selected = 'details').id('settings.profile')
      this.separator()
      Row() { this.entry('account','账号 ID',api.userId,'copy') }.onClick(() => this.copyId())
        .accessibilityText(this.copied?'账号 ID 已复制':'复制账号 ID').id('settings.copy-id')
    }.borderRadius(26).backgroundColor(Color.White)
    this.section('登录方式')
    Column() {
      ForEach(this.rows,(ch:LoginChannel,i:number) => {
        if (i) { this.separator() }
        if (ch.provider === 'apple') {
          Row() {
            this.entry('account','Apple 登录',ch.bound ? ch.masked_value||'已绑定' : '未绑定')
          }.onClick(() => this.getUIContext().getPromptAction().showToast({message:'请在 iOS 客户端管理 Apple 登录'}))
        } else {
          Row() {
            this.entry(ch.provider === 'phone'?'phone':'mail',this.label(ch.provider),ch.bound ? ch.masked_value:'未绑定','more')
          }.onClick(() => {
            if (ch.bound) this.provider = ch.provider
            this.selected = ch.provider
          })
        }
      })
    }.borderRadius(26).backgroundColor(Color.White)
    this.section('安全管理')
    Column() {
      this.entry('clock','最近登录',this.signedAt())
      this.separator()
      Row() { this.entry('deactivate',this.pending ? '取消注销申请' : '注销账号','','more') }
        .onClick(() => {
          if (this.pending) {
            AlertDialog.show({title:'取消注销申请？',message:'取消后将保留此账号和相关记录。',
              primaryButton:{value:'返回',action:() => {}},secondaryButton:{value:'确认取消',action:() => this.cancelRequest()}})
          } else this.selected = 'delete'
        })
    }.borderRadius(26).backgroundColor(Color.White)
    Button('退出登录').backgroundColor(Color.White).fontColor('#DF342B').width('100%').height(48).margin({top:18})
      .onClick(() => {
        AlertDialog.show({title:'退出登录？',message:'退出后，需重新登录此账号才能查看本机保留的个人记录。'+
          (session.active ? '\n当前徒步将暂停，草稿保留在本机。' : ''),
          primaryButton:{value:'取消',action:() => {}},secondaryButton:{value:'退出登录',action:() => this.logout()}})
      })
  }
  @Builder
  options() {
    Text(this.advanced ? '收起高级选项  ⌃' : '显示高级选项  ﹀').fontColor(PINE).fontSize(14)
      .onClick(() => this.getUIContext().animateTo({duration:200,curve:Curve.EaseOut},() => { this.advanced = !this.advanced }))
    if (this.advanced) {
      Column({space:12}) {
        Row() {
          Text('立即注销').layoutWeight(1)
          Toggle({type:ToggleType.Switch,isOn:this.immediate}).selectedColor(PINE).onChange((v:boolean) => this.immediate = v)
        }
        if (!this.immediate) {
          Text('倒计时 '+this.hours+' 小时')
          Slider({min:1,max:168,step:1,value:this.hours}).selectedColor(PINE).onChange((n:number) => this.hours = Math.round(n))
        }
        Row() {
          Text('匿名化个人信息').layoutWeight(1)
          Toggle({type:ToggleType.Switch,isOn:this.anonymize}).selectedColor(PINE).onChange((v:boolean) => this.anonymize = v)
        }
        Row() {
          Text('删除关联数据').layoutWeight(1)
          Toggle({type:ToggleType.Switch,isOn:this.deleteRelated}).selectedColor(PINE).onChange((v:boolean) => this.deleteRelated = v)
        }
        Text('数据保留 '+this.retention+' 天')
        Slider({min:0,max:365,step:1,value:this.retention}).selectedColor(PINE).onChange((n:number) => this.retention = Math.round(n))
        TextInput({text:this.reason,placeholder:'注销原因（选填）'}).maxLength(256).onChange((s:string) => this.reason = s)
      }.padding(16).backgroundColor(Color.White).borderRadius(24).enabled(!this.otp)
    }
  }
  @Builder
  form() {
    Column({space:16}) {
      Text(this.selected === 'delete' ? '注销后账号将无法继续使用，请先导出要保留的徒步记录。' :
        this.ticket ? '输入新的'+(this.selected === 'phone' ? '手机号' : '邮箱') : '请验证已绑定的登录方式')
      if (!this.ticket && !this.otp) {
        Row({space:6}) {
          ForEach(this.rows.filter((ch:LoginChannel) => ch.bound && ch.provider !== 'apple'),(ch:LoginChannel) => {
            Button(ch.masked_value).fontSize(13).backgroundColor(this.provider === ch.provider ? PINE : MUTE)
              .onClick(() => {this.provider = ch.provider; this.target = ''})
          })
        }
      }
      if (this.selected === 'delete') {
        this.options()
      }
      if (!this.provider) { Text('当前账号没有可用于验证的手机号或邮箱。').fontColor(MUTE) }
      if (this.ticket || this.selected === 'delete') {
        TextInput({text:this.target,placeholder:'请输入完整手机号（含区号）或邮箱'}).enabled(!this.otp)
          .backgroundColor(Color.White).onChange((v:string) => {this.target=v})
      }
      if (this.otp) {
        TextInput({text:this.code,placeholder:'输入验证码'}).type(InputType.Number).maxLength(6)
          .backgroundColor(Color.White).onChange((v:string) => {
            this.code = v
            if (v.length === 6 && this.selected !== 'delete') this.verify()
          })
        Text(this.cooldown ? '重新发送 ('+this.cooldown+'s)' : '重新发送').fontColor(this.cooldown ? MUTE : PINE)
          .onClick(() => {
            if (!this.cooldown && !this.busy) { this.otp = ''; this.code = ''; this.verify() }
          })
      }
      Button(this.otp ? '确认验证' : '获取验证码').width('100%').height(52).backgroundColor(PINE)
        .enabled(!!this.provider && (!(this.ticket || this.selected === 'delete') || !!this.target.trim()) && (!this.otp || this.code.length === 6))
        .onClick(() => {
          if (this.otp && this.selected === 'delete') {
            AlertDialog.show({title:'确认注销当前账号？',message:(this.immediate ? '将立即注销' : '将在 '+this.hours+' 小时后注销')+(this.deleteRelated ? '并删除关联数据' : '')+'，此操作可能无法恢复。',
              primaryButton:{value:'取消',action:() => {}},secondaryButton:{value:'确认注销',action:() => this.verify()}})
          } else this.verify()
        })
    }.padding({top:20})
  }
  build() {
    Column() {
      Header({title:this.selected === 'details' ? '账号信息' : this.selected === 'delete' ? '注销账号' :
        this.selected ? this.label(this.selected) : '账号与安全',back:() => {
        if (this.busy) return
        if (this.selected) this.reset()
        else this.navigate('back','')
      }})
      Scroll() {
        Column() {
          if (this.selected === 'details') { this.details() } else if (this.selected) { this.form() } else { this.listView() }
          if (this.busy) { LoadingProgress().height(30).width(30) }
          if (this.error) {
            Text(this.error+(this.selected ? '' : ' · 重试')).fontColor('#B33632').padding(12)
              .onClick(() => { if (!this.selected) this.load() })
          }
        }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.busy).padding({left:16,right:16,bottom:40})
      }.layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({top:46}).backgroundColor(MIST)
  }
}
