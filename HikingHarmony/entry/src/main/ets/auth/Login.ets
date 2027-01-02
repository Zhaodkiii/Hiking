import { i18n } from '@kit.LocalizationKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import { Region, regions, parsePhone, validLogin, maskedLogin } from './LoginDestination'
import { preferences } from '@kit.ArkData'
import { api } from '../core/Api'
import { Navigate, PINE, MUTE, INK } from '../core/Theme'

interface Otp { otp_id: string, expires_in: number }

let backAction: (()=>void) | undefined
export function loginBack():boolean {
  if (!backAction) return false
  backAction()
  return true
}

@Component
export struct Login {
  navigate: Navigate = () => {}
  @State step: number = 0
  @State kind: string = 'phone'
  @State policy: boolean = false
  @State accepted: boolean = false
  @State input: string = ''
  @State prefix: string = '+86'
  @State otp: string = ''
  @State code: string = ''
  @State waiting: number = 0
  @State busy: boolean = false
  @State error: string = ''
  @State shake: number = 0
  @State sent:boolean = false
  private sentTimer:number = -1
  private timer: number = -1
  private focusTimer:number = -1
  private shakeTimer:number = -1
  private mounted:boolean = true
  @State codeFocused:boolean = false
  private expiredAt: number = 0

  aboutToAppear():void {
    this.mounted = true
    try {
      const country = i18n.System.getSystemRegion()
      this.prefix = regions.find((r:Region) => r.country === country)?.dial ?? '+86'
    } catch (_) { this.prefix = '+86' }
    backAction = () => {
      if (this.policy) this.answer(false)
      else this.goBack()
    }
    try {
      const saved = preferences.getPreferencesSync(getContext(this),{name:'legal'})
      this.accepted = saved?.getSync('loginAgreement',false) === true
    } catch (_) { this.accepted = false }
    this.policy = !this.accepted
  }

  private answer(accept:boolean):void {
    this.accepted = accept
    this.policy = false
    this.error = ''
    try {
      const saved = preferences.getPreferencesSync(getContext(this),{name:'legal'})
      saved?.putSync('loginAgreement',accept)
      saved?.flush().catch(() => {})
    } catch (_) { /* Ask again on the next visit if no storage is available. */ }
  }

  aboutToDisappear(): void {
    this.mounted = false
    backAction = undefined
    clearInterval(this.timer)
    clearTimeout(this.sentTimer)
    clearTimeout(this.shakeTimer)
    clearTimeout(this.focusTimer)
  }

  private target(): string {
    return this.kind === 'phone' ? this.prefix + this.input : this.input.trim().toLowerCase()
  }

  private focusField():void {
    clearTimeout(this.focusTimer)
    this.focusTimer = setTimeout(() => {
      if (this.mounted && this.step && !this.busy) {
        this.getUIContext().getFocusController().requestFocus(this.step === 1 ? 'login-target' : 'login-code')
      }
    },90)
  }

  private changeInput(value:string):void {
    if (this.busy || this.step !== 1) return
    if (this.kind === 'phone') {
      const number = parsePhone(value,this.prefix)
      this.prefix = number.dial
      this.input = number.number
    } else this.input = value
    this.error = ''
  }

  private moveTo(next:number):void {
    this.getUIContext().animateTo({duration:235,curve:Curve.EaseOut},() => { this.step = next })
    this.focusField()
  }

  private open(kind: string): void {
    if (!this.accepted) {
      this.policy = true
      this.error = '请先阅读并同意服务条款和隐私协议'
      this.getUIContext().animateTo({duration:70, iterations:4, playMode:PlayMode.Alternate}, () => { this.shake = 7 })
      clearTimeout(this.shakeTimer)
      this.shakeTimer = setTimeout(() => { this.shake = 0 },300)
      return
    }
    this.kind = kind
    this.input = ''
    this.error = ''
    if (kind === 'device') this.submit()
    else this.moveTo(1)
  }

  private goBack(): void {
    if (this.busy) return
    this.error = ''
    this.code = ''
    this.sent = false
    clearTimeout(this.sentTimer)
    if (this.step === 0) this.navigate('back','')
    else {
      this.otp = ''
      this.waiting = 0
      clearInterval(this.timer)
      this.moveTo(this.step-1)
    }
  }

  private async submit(): Promise<void> {
    if (this.busy || !this.accepted || !this.mounted) return
    if (this.step && !validLogin(this.kind,this.input,this.prefix)) return
    if (this.step === 2 && ((!this.code && this.waiting > 0) || (this.code && this.code.length !== 6))) return
    this.error = ''
    this.busy = true
    try {
      if (this.step === 1 || (this.step === 2 && this.code.length === 0)) {
        const data = JSON.parse(await api.sendCode(this.kind, this.target())) as Otp
        if (!this.mounted) return
        if (!data.otp_id) throw new Error('未获取到验证码，请重试')
        this.otp = data.otp_id
        this.moveTo(2)
        this.sent = true
        clearTimeout(this.sentTimer)
        this.sentTimer = setTimeout(() => { this.sent = false },2000)
        this.code = ''
        this.expiredAt = Date.now() + 60000
        this.waiting = 60
        clearInterval(this.timer)
        this.timer = setInterval(() => {
          this.waiting = Math.max(0, Math.ceil((this.expiredAt - Date.now()) / 1000))
          if (!this.waiting) clearInterval(this.timer)
        }, 1000)
      } else {
        await api.login(this.kind, this.target(), this.otp, this.code)
        if (this.mounted) this.navigate('signedIn','')
      }
    } catch (e) {
      if (!this.mounted) return
      this.focusField()
      this.code = ''
      this.error = (e as Error).message || '连接失败，请检查网络后重试'
    } finally { this.busy = false }
  }

  @Builder
  cover(full: boolean) {
    Stack({alignContent:Alignment.TopStart}) {
      Image($r('app.media.login_dawn')).width('100%').height('100%').objectFit(ImageFit.Cover)
        .opacity(full ? 1 : 0.26).grayscale(full ? 0 : 0.85)
      Column().width('100%').height('100%')
        .linearGradient({angle:180,colors:[['#00FFFFFF',full ? 0.72 : 0.35],['#FFFFFFFF',1]]})
      Button(full ? '×' : '‹').fontColor(INK).fontSize(full ? 28 : 34).width(46).height(46)
        .border({width:0.5,color:'#30000000'}).backgroundColor('#66FFFFFF')
        .margin({left:16,top:16}).onClick(() => this.goBack()).id('login-close')
      if (this.sent && !full) {
        Row({space:7}) {
          Text('✓').fontColor(Color.White).fontSize(12).width(16).height(16).textAlign(TextAlign.Center)
            .backgroundColor('#26C853').borderRadius(9)
          Text('验证码已发送').fontSize(14).fontWeight(FontWeight.Medium)
        }.backgroundColor('#EDF1F1F5').padding({left:15,right:15,top:11,bottom:11}).borderRadius(25)
          .shadow({radius:12,color:'#23000000',offsetY:4}).position({x:'50%',y:72}).markAnchor({x:'50%'})
      }
    }.width('100%').height(full ? '50%' : 151)
  }
  @Builder
  welcome() {
    this.cover(true)
    Column({space:7}) {
      Text('在路上').fontSize(34).fontWeight(FontWeight.Bold)
      Text('登录后，同步徒步记录与收藏的线路').fontSize(15).fontColor(MUTE)
    }.alignItems(HorizontalAlign.Start).width('100%').padding({left:26,right:26})
    Blank(16)
    Column({space:14}) {
      Button('手机号登录').fontColor(Color.White).fontWeight(FontWeight.Bold).fontSize(18).width('100%').height(54).borderRadius(27)
        .backgroundColor(Color.Black).id('phone-login').onClick(() => this.open('phone'))
      Button('邮箱登录').fontWeight(FontWeight.Bold).fontColor(PINE).fontSize(17).width('100%').height(54).borderRadius(27)
        .backgroundColor('#EDF4F2').border({width:1.5,color:PINE}).id('email-login').onClick(() => this.open('email'))
      Button('游客模式').fontSize(15).fontWeight(FontWeight.Bold).fontColor(PINE)
        .backgroundColor(Color.Transparent).height(44).id('guest-login').onClick(() => this.open('device'))
    }.padding({left:22,right:22}).enabled(!this.busy)
    Blank(8)
    Row() {
      Checkbox().select(this.accepted).width(18).height(18).selectedColor(PINE).id('agree')
        .onChange((v: boolean) => { this.accepted = v; this.error = '' })
      Text('我已阅读并同意').fontSize(12).fontColor(MUTE).onClick(() => { this.accepted = !this.accepted })
      Text('《服务条款》').fontSize(12).fontColor(PINE).onClick(() => this.navigate('terms',''))
      Text('和').fontSize(12).fontColor(MUTE)
      Text('《隐私协议》').fontSize(12).fontColor(PINE).onClick(() => this.navigate('privacyPolicy',''))
    }.translate({x:this.shake}).padding({bottom:38})
  }
  @Builder
  challenge() {
    this.cover(false)
    Column({space:10}) {
      Text(this.step === 2 ? '输入验证码' : this.kind === 'phone' ? '手机号登录' : '邮箱登录')
        .fontSize(32).fontWeight(FontWeight.Bold)
      Text(this.step === 2 ? '已发送至 ' + maskedLogin(this.kind,this.input,this.prefix) :
        this.kind === 'phone' ? '我们将发送短信验证码' : '我们将发送邮箱验证码').fontSize(16).fontColor(MUTE)
      if (this.step === 1) {
        Row() {
          if (this.kind === 'phone') {
            Text(this.prefix + ' ﹀').fontSize(19).fontColor(PINE).height(48).margin({right:12})
              .bindMenu(regions.map((r:Region):MenuElement => {
                return {value:r.name+'  '+r.dial,action:() => {
                  this.prefix = r.dial
                  this.error = ''
                  this.focusField()
                }}
              })).accessibilityText('选择国家或地区 '+this.prefix)
            Divider().vertical(true).height(22).color('#DADCDC').margin({right:12})
          }
          TextInput({text:this.input, placeholder:this.kind === 'phone' ? '请输入手机号码' : '请输入邮箱地址'})
            .type(this.kind === 'phone' ? InputType.PhoneNumber : InputType.Email).defaultFocus(true).layoutWeight(1)
            .contentType(this.kind === 'phone' ? ContentType.PHONE_NUMBER : ContentType.EMAIL_ADDRESS)
            .maxLength(this.kind === 'phone' ? 32 : 254).backgroundColor(Color.Transparent)
            .fontSize(19).padding(0).caretColor(PINE).id('login-target').height(50)
            .enterKeyType(EnterKeyType.Send).onSubmit(() => this.submit())
            .onChange((value:string) => this.changeInput(value))
          if (this.input) {
            Text('×').fontSize(19).fontColor(Color.White).textAlign(TextAlign.Center).width(21).height(21)
              .backgroundColor('#A0A3A2').borderRadius(11).margin(10).accessibilityText('清空')
              .onClick(() => { this.changeInput(''); this.focusField() })
          }
        }.margin({top:30}).border({width:{bottom:0.5},color:'#DADCDC'}).enabled(!this.busy)
        Button('获取验证码').width('100%').height(54).borderRadius(27).fontSize(17).fontWeight(FontWeight.Bold)
          .backgroundColor(validLogin(this.kind,this.input,this.prefix) ? PINE : '#7F397462').margin({top:20}).id('send-code')
          .enabled(!this.busy && validLogin(this.kind,this.input,this.prefix))
          .onClick(() => this.submit())
      } else {
        Stack() {
          Row({space:10}) {
            ForEach([0,1,2,3,4,5], (n:number) => {
              Stack() {
                Text(this.code.charAt(n)).fontSize(28).textAlign(TextAlign.Center)
                if (this.code.length === n && this.codeFocused) {
                  Column().width(2).height(26).backgroundColor(PINE)
                }
              }.height(56).layoutWeight(1)
                .border({width:{bottom:this.code.length === n ? 2 : 0.5},color:this.code.length === n ? PINE : '#DADCDC'})
            })
          }
          TextInput({text:this.code}).type(deviceInfo.sdkApiVersion >= 20 && deviceInfo.productModel.toLowerCase() !== 'emulator' ? InputType.ONE_TIME_CODE : InputType.Number)
            .maxLength(6).opacity(0.01).defaultFocus(true).enabled(!this.busy).accessibilityText('输入六位验证码')
            .onFocus(() => { this.codeFocused = true }).onBlur(() => { this.codeFocused = false })
            .height(60).id('login-code').onChange((v:string) => {
              if (this.busy) return
              this.code = v.replace(/\D/g,'')
              if (this.code) this.error = ''
              if (this.code.length === 6) this.submit()
            })
        }.margin({top:22})
        Text(this.waiting > 0 ? '重新发送 (' + this.waiting + 's)' : '重新发送')
          .fontSize(16).fontColor(this.waiting > 0 ? MUTE : PINE).margin({top:30})
          .onClick(() => { if (!this.busy && !this.waiting) { this.code = ''; this.submit() } })
        Text(this.kind === 'email' ? '请查看收件箱或垃圾邮件。验证码 5 分钟内有效，请勿泄露给他人。' : '安全提示：验证码 5 分钟内有效，请勿泄露给他人。如未收到验证码，请检查短信是否被拦截。')
          .fontSize(13).fontColor(MUTE).lineHeight(20).margin({top:18})
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({left:26,right:26})
      .transition(TransitionEffect.move(TransitionEdge.END).combine(TransitionEffect.OPACITY))
    if (this.error) {
      Text(this.error).width('100%').padding({left:26,right:26,top:6}).fontSize(14).fontColor('#AB302A')
    }
    Blank()
  }

  @Builder
  agreement() {
    Column({space:14}) {
      Column().width(60).height(5).backgroundColor('#36000000').borderRadius(3).alignSelf(ItemAlign.Center)
      Text('温馨提示').width('100%').fontSize(20).fontWeight(FontWeight.Bold).textAlign(TextAlign.Center)
      Text('欢迎使用「在路上」。在使用前，请认真阅读并理解以下协议。').fontColor(MUTE).fontSize(16).lineHeight(24)
      Row() {
        Text('服务条款').fontColor(PINE).fontWeight(FontWeight.Bold).onClick(() => this.navigate('terms',''))
        Text('、')
        Text('隐私协议').fontColor(PINE).fontWeight(FontWeight.Bold).onClick(() => this.navigate('privacyPolicy',''))
      }
      Text('使用参考线路时，请结合现场路况与标识选择行进方向。').fontWeight(FontWeight.Bold).lineHeight(24)
      Scroll() {
        Column({space:12}) {
          Text('•  常用设备信息：用于检查网络环境、保障账号与数据安全。').fontColor(MUTE).lineHeight(24)
          Text('•  位置信息：用于提供与位置相关的页面展示和服务。').fontColor(MUTE).lineHeight(24)
          Text('•  相机与照片仅在拍照或选择图片时使用。').fontColor(MUTE).lineHeight(24)
        }.alignItems(HorizontalAlign.Start).width('100%').padding({left:3,right:12})
      }.height(110).align(Alignment.Top).scrollBar(BarState.Off)
      Row({space:12}) {
        Button('不同意').backgroundColor(Color.Transparent).fontColor(INK).layoutWeight(1).height(48)
          .onClick(() => this.answer(false))
        Button('同意并继续').backgroundColor(PINE).fontColor(Color.White).layoutWeight(1).height(48)
          .borderRadius(24).onClick(() => this.answer(true)).id('accept-agreement')
      }
    }.alignItems(HorizontalAlign.Start).padding({left:24,right:24,top:6,bottom:50}).width('95%').backgroundColor(Color.White).borderRadius(42)
      .margin({bottom:10}).transition(TransitionEffect.move(TransitionEdge.BOTTOM))
  }

  build() {
    Stack({alignContent:Alignment.Bottom}) {
    Column() {
      if (this.step === 0) { this.welcome() } else { this.challenge() }
      if (this.step === 0 && this.error) {
        Text(this.error).fontColor('#AB302A').fontSize(14).padding(12)
      }
      if (this.busy) { LoadingProgress().width(30).height(30).color(PINE) }
    }.backgroundColor(Color.White).width('100%').height('93%').padding({bottom:16})
    .borderRadius({topLeft:36,topRight:36}).clip(true)
    if (this.policy) {
      Column().width('100%').height('100%').backgroundColor('#1C000000').onClick(() => {})
      this.agreement()
    }
    }.height('100%').width('100%').transition(TransitionEffect.move(TransitionEdge.BOTTOM))
  }
}
