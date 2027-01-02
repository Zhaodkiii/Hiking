import { Message, Person, Portrait } from '../social/Common'
import { ChatPicture } from '../social/Photos'

// Review an immutable window while the user reads older comments. Still apply
// retractions and moderation changes immediately, including image visibility.
@Component
export struct LiveMessages {
  @Prop @Watch('refresh') lines:Message[]=[]
  @Prop maxWidthVp:number=282
  @Prop heightLimit:number=184
  open:()=>void=()=>{}
  inspect:(person:Person)=>void=()=>{}
  @State private visible:Message[]=[]
  @State private arrived:number=0
  private feed:Scroller=new Scroller()
  private reading:boolean=false
  private job:number=-1
  private touching:boolean=false
  private seen:Set<string>=new Set<string>()

  aboutToAppear():void {this.refresh()}
  aboutToDisappear():void {clearTimeout(this.job)}
  private refresh():void {
    if (!this.lines.length) {this.reading=false;this.visible=[];this.arrived=0;return}
    const latest=this.lines[this.lines.length-1]
    if (latest.mine && !this.seen.has(latest.id)) this.reading=false
    if (this.reading) {
      const kept=new Set(this.visible.map((m:Message)=>m.id))
      this.visible=this.lines.filter((m:Message)=>kept.has(m.id))
      this.arrived=this.lines.filter((m:Message)=>!this.seen.has(m.id)).length
      if (this.visible.length) return
    }
    this.latest()
  }
  private latest():void {
    this.visible=this.lines
    this.seen=new Set(this.lines.map((m:Message)=>m.id))
    this.arrived=0
    this.reading=false
    clearTimeout(this.job)
    this.job=setTimeout(()=>{if (!this.reading) this.feed.scrollEdge(Edge.Bottom)},30)
  }
  private text(m:Message):string {
    if (m.presentation==='folded' || m.attachments?.[0]?.visibility==='folded') return '：[已折叠图片]'
    if (!m.body && m.attachments?.[0]?.visibility==='visible') return ''
    return '：'+(m.body || m.pin?.label || m.resource?.title || m.resource?.name || m.card?.summary ||
      (m.attachments?.length?'[图片]':'[消息]'))
  }
  @Builder
  private bubble(m:Message) {
    Row({space:5}) {
      Stack() {
        Portrait({name:m.mine?'我':m.author?.name||'徒步者',url:m.author?.avatar_url||'',
          diameter:20,lookIndex:m.author?.avatar_look?.style??-1})
      }.width(21).height(21).borderRadius(11).border({width:.7,color:'#80FFFFFF'})
        .onClick(()=>{if (m.author && !m.mine) this.inspect(m.author); else this.open()})
      Text() {
        Span((m.mine?'我':m.author?.name||'徒步者')+(m.identity==='offsite'?' · 场外':''))
          .fontColor('#94FABD').fontWeight(FontWeight.Medium)
        Span(this.text(m))
      }.fontSize(15).fontColor(Color.White).maxLines(2).textOverflow({overflow:TextOverflow.Ellipsis})
        .flexShrink(1).onClick(this.open)
      if (m.presentation!=='folded' && m.attachments?.[0]?.visibility==='visible' && m.attachments[0].media_id) {
        ChatPicture({mediaId:m.attachments[0].media_id,side:56})
      }
    }.padding({left:9,right:11,top:6,bottom:6}).backgroundColor('#C7131313').borderRadius(17)
      .constraintSize({maxWidth:this.maxWidthVp}).transition(TransitionEffect.translate({y:10}).combine(TransitionEffect.OPACITY))
  }
  build() {
    Column({space:4}) {
      Scroll(this.feed) {
        Column({space:4}) {
          ForEach(this.visible,(m:Message)=>{this.bubble(m)},(m:Message)=>JSON.stringify(m))
        }.alignItems(HorizontalAlign.Start)
      }.scrollBar(BarState.Off).constraintSize({maxHeight:Math.max(32,this.heightLimit-(this.arrived?42:0))})
        .onTouch((event:TouchEvent)=>{
          if (event.type===TouchType.Down) this.touching=true
          if (event.type===TouchType.Move && this.touching) this.reading=true
          if (event.type===TouchType.Up || event.type===TouchType.Cancel) this.touching=false
        }).onScrollStop(()=>{if (this.reading && this.feed.isAtEnd()) this.latest()})
        .id('chat.liveComments')
      if (this.arrived) {
        Button('↓  '+this.arrived+' 条新消息').fontColor(Color.White).fontSize(13).height(36)
          .backgroundColor('#035C36').onClick(()=>this.latest()).id('chat.liveLatest')
      }
    }.alignItems(HorizontalAlign.Start).constraintSize({maxWidth:this.maxWidthVp,maxHeight:this.heightLimit})
  }
}
