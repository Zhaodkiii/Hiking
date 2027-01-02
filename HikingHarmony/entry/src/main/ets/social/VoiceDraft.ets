import { audio } from '@kit.AudioKit'
import { abilityAccessCtrl, common } from '@kit.AbilityKit'
import { accessibility } from '@kit.AccessibilityKit'
import { SymbolIcon, BLUE, MUTED, two } from './Common'
import { Recognizer, SpeechFrames, MAX_FRAMES } from './SpeechTypes'
import { supportsSpeech, createRecognizer } from './SpeechBridge'

const UNAVAILABLE = '此设备暂无本机普通话识别能力，请改用文字输入。'
const RETRY = '未能识别，请重录或改用文字输入。'

// Voice is a local editing tool. No recording, path or transcript is submitted by this sheet.
@Component
export struct VoiceDraft {
  accept:(text:string)=>void = () => {}
  dismiss:()=>void = () => {}
  @StorageProp('hikingForeground') @Watch('activity') foreground:boolean = true
  @State private ready:boolean = false
  @State private denied:boolean = false
  @State private authorizing:boolean = false
  @State private recording:boolean = false
  @State private finalizing:boolean = false
  @State private cancelOnRelease:boolean = false
  @State private reviewing:boolean = false
  @State private transcript:string = ''
  @State private issue:string = ''
  @State private seconds:number = 0
  @State private levels:number[] = new Array<number>(32).fill(0)
  @State private guided:boolean = false
  private alive:boolean = true
  private epoch:number = 0
  private timer:number = -1
  private timeout:number = -1
  private initialY:number = 0
  private engine?:Recognizer
  private microphone?:audio.AudioCapturer
  private frames?:SpeechFrames

  aboutToAppear():void {
    this.alive = true
    try { this.guided = accessibility.isOpenTouchGuideSync() } catch (_) {}
    this.inspect()
  }
  aboutToDisappear():void {
    this.alive = false
    this.reset()
    this.transcript = ''
  }
  private activity():void {
    if (!this.foreground) this.reset()
    else this.inspect()
  }
  private current(id:number):boolean {
    return id === this.epoch && this.alive && this.foreground
  }
  private inspect():void {
    if (!supportsSpeech()) { this.issue=UNAVAILABLE; this.ready=false; return }
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
      this.ready = abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        ctx.applicationInfo.accessTokenId,'ohos.permission.MICROPHONE') === 0
      if (this.ready) { this.issue=''; this.denied=false }
    } catch (_) { this.ready=false }
  }
  private async authorize():Promise<void> {
    if (this.authorizing || !this.foreground || !supportsSpeech()) return
    this.authorizing=true
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
      const manager = abilityAccessCtrl.createAtManager()
      if (this.denied) await manager.requestPermissionOnSetting(ctx,['ohos.permission.MICROPHONE'])
      else await manager.requestPermissionsFromUser(ctx,['ohos.permission.MICROPHONE'])
    } catch (_) { /* Re-check the actual system grant after the permission dialog closes. */ }
    if (!this.alive) return
    this.authorizing=false
    this.inspect()
    if (!this.ready) {
      this.denied = true
      this.issue = '未获麦克风权限，可以继续使用文字输入。'
    }
  }
  private async release(input:audio.AudioCapturer):Promise<void> {
    try { input.off('readData') } catch (_) {}
    try { input.off('audioInterrupt') } catch (_) {}
    try { await input.stop() } catch (_) {}
    try { await input.release() } catch (_) {}
  }
  private stopInput():void {
    clearInterval(this.timer)
    const input = this.microphone
    this.microphone = undefined
    if (input) this.release(input)
  }
  private reset(message:string=''):void {
    this.epoch++
    this.stopInput()
    clearTimeout(this.timeout)
    this.frames = undefined
    this.engine?.close()
    this.engine = undefined
    this.cancelOnRelease = false
    this.recording = false
    this.finalizing = false
    this.issue = message
  }
  private complete(id:number,text:string):void {
    if (!this.current(id)) return
    if (this.cancelOnRelease) { this.reset(); return }
    if (!text.trim()) { this.reset(RETRY); return }
    this.reset()
    this.transcript = text.trim()
    this.reviewing = true
  }
  private async start():Promise<void> {
    if (!this.ready || this.recording || this.finalizing || !this.foreground || this.reviewing) return
    this.reset()
    const id = this.epoch
    this.seconds=0
    this.levels = new Array<number>(32).fill(0)
    this.recording=true
    this.timeout=setTimeout(() => {
      if (this.current(id)) this.reset('麦克风启动超时，请重试。')
    },5000)
    try {
      const engine = await createRecognizer()
      if (!this.current(id)) { engine.close(); return }
      this.engine = engine
      engine.listen({
        started:() => { this.beginCapture(id,engine) },
        completed:(text:string) => this.complete(id,text),
        failed:() => { if (this.current(id)) this.reset(RETRY) }
      })
    } catch (_) { if (this.current(id)) this.reset(UNAVAILABLE) }
  }

  private async beginCapture(id:number,engine:Recognizer):Promise<void> {
    if (!this.current(id) || !this.recording) return
    try {
      const input = await audio.createAudioCapturer({
        streamInfo:{samplingRate:audio.AudioSamplingRate.SAMPLE_RATE_16000,channels:audio.AudioChannel.CHANNEL_1,
          sampleFormat:audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,encodingType:audio.AudioEncodingType.ENCODING_TYPE_RAW},
        capturerInfo:{source:audio.SourceType.SOURCE_TYPE_VOICE_RECOGNITION,capturerFlags:0}
      })
      if (!this.current(id) || !this.recording) { this.release(input); return }
      this.microphone = input
      const frames = new SpeechFrames((packet:Uint8Array) => {
        if (this.current(id)) engine.write(packet)
      })
      this.frames = frames
      input.on('audioInterrupt',() => {
        if (this.current(id) && this.recording) this.reset('录音被中断，请重试。')
      })
      input.on('readData',(buffer:ArrayBuffer) => {
        if (!this.current(id) || !this.recording) return
        try {
          frames.append(new Uint8Array(buffer))
          if (frames.frames >= MAX_FRAMES) { this.finish(); return }
          const samples = new Int16Array(buffer)
          let sum = 0
          for (let n=0;n<samples.length;n++) sum += samples[n]*samples[n]
          const power = Math.min(1,Math.sqrt(sum/Math.max(1,samples.length))*12/32768)
          this.levels = this.levels.slice(1).concat([power])
        } catch (_) { if (this.current(id)) this.reset(RETRY) }
      })
      await input.start()
      if (!this.current(id) || !this.recording) return
      clearTimeout(this.timeout)
      const started = Date.now()
      this.timer = setInterval(() => {
        if (!this.current(id)) return
        this.seconds = Math.floor((Date.now()-started)/1000)
        if (this.seconds>=60) this.finish()
      },200)
    } catch (_) { if (this.current(id)) this.reset('麦克风启动失败，请重试。') }
  }

  private finish():void {
    if (!this.recording) return
    if (this.cancelOnRelease || !this.engine || !this.frames) { this.reset(); return }
    this.recording = false
    this.finalizing = true
    this.stopInput()
    const id = this.epoch
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => { if (this.current(id)) this.reset(RETRY) },8000)
    try {
      this.frames.flush()
      this.engine.finish()
    } catch (_) { this.reset(RETRY) }
  }
  private hold(e:TouchEvent):void {
    if (this.guided) return
    if (e.type === TouchType.Down && !this.recording && e.touches.length) {
      this.initialY = e.touches[0].windowY
      this.start()
    } else if (e.type === TouchType.Move && this.recording && e.touches.length) {
      this.cancelOnRelease = this.initialY-e.touches[0].windowY > 60
    } else if (e.type === TouchType.Up) this.finish()
    else if (e.type === TouchType.Cancel) this.reset()
  }

  build() {
    Column({space:16}) {
      Row() {
        Text('取消').height(44).width(60).fontColor(BLUE).onClick(() => { this.reset(); this.dismiss() })
        Text('语音转文字').fontWeight(FontWeight.Bold).fontSize(17).textAlign(TextAlign.Center).layoutWeight(1)
          .fontColor(this.recording ? Color.White : Color.Black)
        Blank().width(60)
      }
      if (this.reviewing) {
        Text('识别结果').fontSize(13).fontColor(MUTED)
        TextArea({text:this.transcript}).fontSize(20).layoutWeight(1).accessibilityText('校对文字')
          .onChange((v:string) => this.transcript=v)
        Row() {
          Button('重新录音').backgroundColor('#EEEEF3').fontColor(BLUE)
            .onClick(() => { this.transcript=''; this.reviewing=false; this.inspect() })
          Blank()
          Button('转入输入框').backgroundColor(BLUE).enabled(!!this.transcript.trim())
            .onClick(() => this.accept(this.transcript))
        }
      } else {
        Blank()
        if (this.recording) {
          Text(two(Math.floor(this.seconds/60))+':'+two(this.seconds%60)).fontSize(28).fontColor(Color.White)
          Row({space:4}) {
            ForEach(this.levels,(v:number) => {
              Column().width(3).height(3+46*v).borderRadius(2).backgroundColor(this.cancelOnRelease ? '#FF453A' : '#30D158')
            },(v:number,i:number) => String(i)+'-'+String(v))
          }.height(52)
        } else if (!this.finalizing) {
          Text(this.issue || '使用麦克风在本机识别普通话，最多 60 秒。音频不上传，校对后可转入输入框。')
            .fontColor(MUTED).textAlign(TextAlign.Center)
        }
        if (this.authorizing || this.finalizing) {
          LoadingProgress().width(38).height(38)
          Text(this.authorizing ? '检查权限' : '正在识别')
        } else if (this.ready) {
          Text(this.guided ? '轻点开始，再次轻点结束' : this.cancelOnRelease ? '松开取消' : '向上滑动取消')
            .fontColor(MUTED).fontSize(13)
          Column({space:8}) {
            SymbolIcon({symbol:'mic',side:34,tint:'#FFFFFF',pen:2.7})
            Text(this.recording ? '松开转文字' : '按住说话').fontColor(Color.White).fontSize(13)
          }.width(114).height(114).borderRadius(57).backgroundColor(this.cancelOnRelease ? '#FF453A' : '#27B85B')
            .justifyContent(FlexAlign.Center).onTouch((e:TouchEvent) => this.hold(e))
            .accessibilityText(this.recording ? '结束录音' : '开始录音')
            .onClick(() => { if (this.guided) { if (this.recording) this.finish(); else this.start() } })
        } else if (supportsSpeech()) {
          Button(this.denied ? '前往设置' : '允许语音输入').backgroundColor(BLUE).onClick(() => this.authorize())
        }
        Blank()
      }
    }.width('100%').height('100%').backgroundColor(this.recording ? '#161616' : '#FFFFFF').padding(20)
  }
}
