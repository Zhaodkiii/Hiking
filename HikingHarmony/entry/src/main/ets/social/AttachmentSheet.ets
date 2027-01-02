import { api } from '../core/Api'
import { IM, BLUE, MUTED, SymbolIcon, Room, encode, uuid, errorLabel } from './Common'

interface ForwardMessages { source_room_id:string, message_ids:string[] }
interface ResourceMessage { client_message_id:string, kind:string, resource:Record<string,string> }

const paths: Record<string,string> = {
  '相册':'M7 4 H24 Q27 4 27 7 V22 Q27 25 24 25 H7 Q4 25 4 22 V7 Q4 4 7 4 Z M4 18 L10 13 L16 19 L20 15 L27 22 M18 9 C18 6 23 6 23 9 C23 12 18 12 18 9 Z M1 10 V25 Q1 28 4 28 H21',
  '地点':'M15 2 C32 2 32 28 15 28 C-2 28 -2 2 15 2 M15 11 V24 M12 9 C12 5 18 5 18 9 C18 13 12 13 12 9',
  '路线':'M4 6 C4 1 11 1 11 6 C11 11 4 11 4 6 M7 10 C7 16 23 14 23 20 M19 24 C19 19 27 19 27 24 C27 29 19 29 19 24',
  '行程':'M5 3 H25 Q28 3 28 6 V24 Q28 27 25 27 H5 Q2 27 2 24 V6 Q2 3 5 3 Z M2 9 H28 M8 14 H11 M14 14 H17 M20 14 H23 M8 19 H11 M14 19 H17 M20 19 H23 M8 23 H11 M14 23 H17',
  '收藏':'M15 2 L19 11 H29 L21 18 L24 28 L15 22 L6 28 L9 18 L1 11 H11 Z'
}
const sources:Record<string,string>={'地点':'hiking/destinations/','路线':'hiking/routes/',
  '行程':'hiking/plans/','收藏':IM+'me/saved/'}
interface TextMessage { body?:string }
interface ShareEntry {
  id:string
  name?:string
  title?:string
  message?:TextMessage
  message_id?:string
  room_id?:string
  available?:boolean
  demo?:boolean
  coverage?:string
  version_id?:string
  visibility?:string
  lifecycle?:string
  route_available?:boolean
  starts_at?:string
  meet_at?:string
}
interface SharePage {items:ShareEntry[];next_cursor?:string;next?:string}
function shareable(key:string,row:ShareEntry):boolean {
  if(key==='收藏')return !!row.available && !!row.room_id && !!row.message_id
  if(!row.id)return false
  if(key==='路线')return !row.demo && row.coverage==='complete' && !!row.version_id
  if(key==='行程')return row.visibility==='public' && row.route_available!==false &&
    Date.parse(row.starts_at||'')>Date.now() && (row.lifecycle==='confirmed'||
      (row.lifecycle==='scheduled'&&(!row.meet_at||Date.parse(row.meet_at)>Date.now())))
  return key==='地点'
}
function command(key:string,row:ShareEntry,client:string):string{
  if(key==='收藏')return encode<ForwardMessages>({source_room_id:row.room_id!,message_ids:[row.message_id!]})
  let item:Record<string,string>={'type':'destination','destination_id':row.id}
  if(key==='行程')item={'type':'plan','plan_id':row.id}
  if(key==='路线')item={'type':'route','route_id':row.id,'version_id':row.version_id!}
  return encode<ResourceMessage>({client_message_id:client,kind:'resource',resource:item})
}

@Component
export struct AttachmentSheet {
  @Prop room: Room
  dismiss:()=>void=()=>{}
  sent:()=>void=()=>{}
  pick:(camera:boolean)=>void=()=>{}
  @State panel:string='相册'
  @State entries:ShareEntry[]=[]
  @State issue:string=''
  @State query:string=''
  @State cursor:string=''
  @State busy:boolean=false
  @State shift:number=0
  private nonce:number=0

  aboutToAppear():void{
    if(!this.room.capabilities.includes('image')) this.switchPanel(this.tabs()[0])
  }
  aboutToDisappear():void{this.nonce++}
  private tabs():string[]{
    const result:string[]=[]
    if(this.room.capabilities.includes('image')) result.push('相册')
    if(this.room.actions?.includes('resource'))result.push('地点','路线','行程')
    if(this.room.actions?.includes('forward'))result.push('收藏')
    return result
  }
  private switchPanel(key:string):void{
    if(key===this.panel)return
    this.panel=key
    this.query=''
    this.entries=[]
    this.issue=''
    this.cursor=''
    this.busy=false
    this.nonce++
    if(key!=='相册')this.load()
  }
  private async load(more:boolean=false):Promise<void>{
    if(this.busy)return
    const seq=++this.nonce
    this.busy=true
    try{
      const page=JSON.parse(await api.get(sources[this.panel]+(more?'?cursor='+encodeURIComponent(this.cursor):''))) as SharePage
      if(seq!==this.nonce)return
      const batch=page.items.filter((item:ShareEntry)=>shareable(this.panel,item))
      this.entries=more?this.entries.concat(batch):batch
      this.cursor=page.next_cursor||page.next||''
      this.issue=''
    }catch(e){
      if(seq===this.nonce)this.issue=errorLabel(e as Error)
    }finally{
      if(seq===this.nonce)this.busy=false
    }
  }
  private label(row:ShareEntry):string{
    return row.name||row.title||row.message?.body||'图片或附件'
  }
  private visibleEntries():ShareEntry[]{
    const query=this.query.trim().toLowerCase()
    return query?this.entries.filter((row:ShareEntry)=>this.label(row).toLowerCase().includes(query)):this.entries
  }
  private settle():void{
    this.getUIContext().animateTo({duration:180,curve:Curve.EaseOut},()=>{this.shift=0})
  }
  private async send(row:ShareEntry,client:string):Promise<void>{
    if(this.busy || !shareable(this.panel,row))return
    const seq=this.nonce
    this.busy=true
    try{
      const base=IM+'rooms/'+this.room.room_id+'/'
      const room=JSON.parse(await api.get(base)) as Room
      if(seq!==this.nonce)return
      const forward=this.panel==='收藏'
      if(room.visibility_revision!==this.room.visibility_revision||!room.actions?.includes(forward?'forward':'resource')){
        throw new Error('会话权限已变化，请重新打开')
      }
      await api.post(base+(forward?'forwards/':'messages/'),command(this.panel,row,client),client)
      if(seq===this.nonce)this.sent()
    }catch(e){
      if(seq===this.nonce)this.issue=errorLabel(e as Error)
    }finally{
      if(seq===this.nonce)this.busy=false
    }
  }
  private ask(row:ShareEntry):void{
    const client=uuid()
    this.getUIContext().showAlertDialog({title:'分享到 '+this.room.title+'？',message:this.label(row),
      primaryButton:{value:'取消',action:()=>{}},secondaryButton:{value:'发送',action:()=>this.send(row,client)}})
  }
  private pixels(path:string):string{
    return path.replace(/[0-9]+/g,(v:string)=>String(this.getUIContext().vp2px(Number(v))))
  }
  @Builder
  private tabBar(){
    Row(){
      ForEach(this.tabs(),(key:string)=>{
        Column({space:1}){
          Path().commands(this.pixels(paths[key])).width(30).height(30).strokeWidth(2.25)
            .fill(Color.Transparent).stroke(this.panel===key?BLUE:'#090909')
          Text(key).fontSize(11).fontColor(this.panel===key?BLUE:'#101010')
        }.height(53).layoutWeight(1).justifyContent(FlexAlign.Center).borderRadius(28)
          .backgroundColor(this.panel===key?'#D9EAFC':Color.Transparent).animation({duration:180})
          .onClick(()=>this.switchPanel(key))
      })
    }.height(65).padding(6).width('91%').backgroundColor('#FCFCFD').borderRadius(34)
      .border({width:0.6,color:'#28000000'}).shadow({radius:14,color:'#16000000',offsetY:3}).margin({bottom:18})
  }
  @Builder
  private album(){
    Row(){
      Stack(){
        Path().commands(this.pixels('M3 8 H10 L13 4 H23 L26 8 H33 Q35 8 35 11 V25 Q35 28 32 28 H4 Q1 28 1 25 V11 Q1 8 3 8 Z M11 17 C11 8 25 8 25 17 C25 26 11 26 11 17'))
          .width(36).height(32).strokeWidth(2.4).stroke('#84868B').fill(Color.Transparent)
      }.width('33.3%').height(242).backgroundColor('#E9E9ED').accessibilityText('拍照').id('chat.camera')
        .onClick(()=>this.pick(true))
      Column({space:46}){
        Text('访问照片，选择要发送的图片').fontColor(MUTED).fontSize(15).textAlign(TextAlign.Center)
        Button('允许访问').fontSize(15).fontWeight(FontWeight.Normal).fontColor('#171717').backgroundColor('#FAFAFA').height(34)
          .border({width:0.5,color:'#19000000'}).onClick(()=>this.pick(false)).id('chat.gallery')
      }.layoutWeight(1)
    }.width('100%')
    Blank()
  }

  @Builder
  private resources(){
    Search({value:this.query,placeholder:'搜索'+this.panel}).width('91%').onChange((s:string)=>this.query=s)
    if(this.issue){ Text(this.issue+' · 重试').fontColor('#B54136').padding(10).onClick(()=>this.load()) }
    List(){
      ForEach(this.visibleEntries(),(r:ShareEntry)=>{
        ListItem(){
          Row(){
            Text(this.label(r)).layoutWeight(1).maxLines(2)
            SymbolIcon({symbol:'chevron',side:15,tint:MUTED})
          }.padding({top:16,bottom:16}).border({width:{bottom:0.5},color:'#DDDDDE'})
            .onClick(()=>this.ask(r))
        }
      })
      if(!this.visibleEntries().length&&!this.busy&&!this.issue){ListItem(){Text(this.query.trim()?'未找到匹配内容':'暂无可分享内容').fontColor(MUTED).padding(24)}}
      if(this.busy){ListItem(){LoadingProgress().width(32).height(32)}}
      if(this.cursor){ListItem(){Text('加载更多').padding(12).fontColor(BLUE).onClick(()=>this.load(true))}}
    }.width('90%').layoutWeight(1)
  }
  build(){
    Stack({alignContent:Alignment.Bottom}){
      Column().width('100%').height('100%').backgroundColor('#4C000000').onClick(this.dismiss)
      Column(){
        Stack(){
          Column({space:14}){
            Row().width(36).height(5).borderRadius(3).backgroundColor('#EFEFF0')
            Row({space:4}){
              Text(this.panel==='相册'?'最近':this.panel).fontColor(MUTED).fontSize(16).fontWeight(FontWeight.Bold)
              if(this.panel==='相册'){SymbolIcon({symbol:'down',side:14,tint:MUTED})}
            }.onClick(()=>{if(this.panel==='相册') this.pick(false)})
          }.padding({bottom:14})
          Row(){
            Button({type:ButtonType.Circle}){SymbolIcon({symbol:'close',side:22})}
              .height(42).width(42).accessibilityText('关闭附件')
              .backgroundColor('#F9F9FA').border({width:0.5,color:'#25000000'}).onClick(this.dismiss)
            Blank()
          }.width('100%').padding({left:14,right:14})
        }.width('100%').height(61)
          .gesture(PanGesture({direction:PanDirection.Vertical}).onActionUpdate((e:GestureEvent)=>this.shift=Math.max(0,e.offsetY))
            .onActionEnd((e:GestureEvent)=>{
              if(this.shift>80 || (this.shift>8 && e.velocityY>900)) this.dismiss()
              else this.settle()
            }).onActionCancel(()=>this.settle()))
        if(this.panel==='相册'){
          this.album()
        }else{
          this.resources()
        }
        this.tabBar()
      }.width('97%').height('66.7%').backgroundColor(Color.White).borderRadius({topLeft:40,topRight:40})
        .clip(true).translate({y:this.shift}).transition(TransitionEffect.move(TransitionEdge.BOTTOM))
    }.width('100%').height('100%')
  }
}
