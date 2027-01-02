import { api } from '../core/Api'
import { Navigate, Thread, Header, MUTED, PINE, errorLabel, encode, stamp } from './Common'

interface SyncMode { mode:string }
interface ReadItems { ids:string[] }
interface OpenNotice { intent:string, installation_id:string, route_ref:string }
interface ReadSnapshot { snapshot:Snapshot }
interface HideNotice { hidden:boolean, revision:string, undo_ref?:string }

interface Notice {
  id: string
  title: string
  summary: string
  scene: string
  revision: string
  route_ref: string
  sort_at: string
  read: boolean
}
interface Counters { service_unread:number }
interface Snapshot { upper_seq:string; filter_hash:string }
interface Notices {
  items:Notice[]
  counters:Counters
  server_time:string
  snapshot:Snapshot
  scoped_unread:number
  next_cursor:string
  has_more:boolean
}
interface Target {kind:string;id:string}
interface Resolution {target:Target}
interface Undo {revision:string;undo_ref:string}

export async function servicePreview(planUnread:number):Promise<Thread|undefined> {
  const data=JSON.parse(await api.post('notifications/sync/',encode<SyncMode>({mode:'bootstrap'}))) as Notices
  const first=data.items.find((r:Notice)=>!r.scene.startsWith('plan.')&&!r.scene.startsWith('outing.'))
  const count=Math.max(0,data.counters.service_unread-planUnread)
  if(!count&&!first) return undefined
  return {kind:'center',room_id:'',type:'center',title:'通知中心',unread:count,revision:0,
    latest_at:first?.sort_at||data.server_time,preview:first?.summary || '查看服务通知'}
}
const groups:string[]=['all','trip','system','social','operation']
const links:Record<string,string> = {'profile':'people','chat':'chat','requests':'requests','trail':'teamChat','plan':'team',
  'approval':'applications','briefing':'briefing','invite':'outings','route':'route','settings':'notification'}

@Component
export struct NoticeCenter {
  navigate: Navigate = () => {}
  @State index:number=0
  @State unread:boolean=false
  @State items:Notice[]=[]
  @State busy:boolean=false
  @State issue:string=''
  @State more:boolean=false
  @State count:number=0
  @State hidden:string=''
  @State opened:string=''
  private snapshot?:Snapshot
  private cursor:string=''
  private undo?:Undo

  aboutToAppear():void {this.fetch()}

  private async fetch(more:boolean=false):Promise<void> {
    this.busy=true
    try {
      const query:Record<string,Object>={'mode':more?'older':'bootstrap','unread_only':this.unread,'group':groups[this.index]}
      if(more) query['cursor']=this.cursor
      const page=JSON.parse(await api.post('notifications/sync/',encode(query))) as Notices
      this.items=more?this.items.concat(page.items):page.items
      this.snapshot=page.snapshot
      this.cursor=page.next_cursor
      this.more=page.has_more
      this.count=page.scoped_unread
      this.issue=''
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }
  private async open(item:Notice):Promise<void> {
    if(this.busy)return
    this.busy=true
    this.opened=item.id
    try {
      if(!item.read) {
        await api.post('notifications/read/',encode<ReadItems>({ids:[item.id]}))
        await this.fetch()
      }
      if (!item.route_ref) return
      const request=encode<OpenNotice>({intent:'open',installation_id:api.deviceId,route_ref:item.route_ref})
      const target=(JSON.parse(await api.post('notifications/resolve/',request)) as Resolution).target
      if(links[target.kind]) this.navigate(links[target.kind],target.id)
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {
      this.busy=false
    }
  }
  private async markRead():Promise<void> {
    if(!this.snapshot||this.busy)return
    this.busy=true
    try {
      await api.post('notifications/read/',encode<ReadSnapshot>({snapshot:this.snapshot}))
      await this.fetch()
    } catch(e) {
      this.issue=errorLabel(e as Error)
    } finally {this.busy=false}
  }
  private async setHidden(item?:Notice):Promise<void> {
    if(this.busy)return
    this.busy=true
    try {
      if(item) {
        this.undo=JSON.parse(await api.post('notifications/items/'+item.id+'/visibility/',
          encode<HideNotice>({hidden:true,revision:item.revision}))) as Undo
        this.hidden=item.id
      } else if(this.undo && this.hidden) {
        await api.post('notifications/items/'+this.hidden+'/visibility/',
          encode<HideNotice>({hidden:false,revision:this.undo.revision,undo_ref:this.undo.undo_ref}))
        this.hidden=''
        this.undo=undefined
      }
      await this.fetch()
    } catch(e) {this.issue=errorLabel(e as Error)}
    finally {this.busy=false}
  }
  build(){
    Column(){
      Header({title:'通知中心',back:()=>this.navigate('back',''),glyph:'↻',action:()=>this.fetch()})
      Row(){
        ForEach(['全部','行程','服务','社交','活动'],(s:string,i:number)=>{
          Text(s).layoutWeight(1).fontSize(14).height(32).textAlign(TextAlign.Center).borderRadius(16)
            .backgroundColor(i===this.index?Color.White:Color.Transparent)
            .onClick(()=>{this.index=i;this.fetch()})
        })
      }.enabled(!this.busy).padding(2).backgroundColor('#12000000').borderRadius(18)
      Row(){
        Checkbox().select(this.unread).selectedColor(PINE).onChange((v:boolean)=>{this.unread=v;this.fetch()})
        Text('仅未读').layoutWeight(1)
        Text('全部已读').fontColor(PINE).enabled(this.count>0).onClick(()=>{
          this.getUIContext().showAlertDialog({title:'全部已读',message:'将本分类下 '+this.count+' 条通知标为已读？',
            primaryButton:{value:'取消',action:()=>{}},secondaryButton:{value:'确认',action:()=>this.markRead()}})
        })
      }.enabled(!this.busy).padding(12)
      if(this.issue) { Text(this.issue).fontColor('#B04030').padding(10) }
      if(this.hidden) { Text('通知已隐藏 · 撤销').padding(12).fontColor(PINE).onClick(()=>this.setHidden()) }
      List({space:10}){
        ForEach(this.items,(n:Notice)=>{
          ListItem(){
            Column({space:9}){
              Row({space:8}){
                if(!n.read){ Row().backgroundColor(PINE).height(8).width(8).borderRadius(4) }
                Text(n.title).fontWeight(FontWeight.Bold).layoutWeight(1)
                Text(stamp(n.sort_at)).fontSize(13).fontColor(MUTED)
              }
              Text(n.summary).fontColor(MUTED).fontSize(15)
              if(this.opened===n.id) {
                Text('隐藏通知').fontColor(PINE).onClick(()=>this.setHidden(n))
              }
            }.alignItems(HorizontalAlign.Start).backgroundColor(Color.White).borderRadius(22).padding(18)
              .width('100%').onClick(()=>this.open(n)).gesture(LongPressGesture().onAction(()=>this.opened=n.id))
          }
        },(n:Notice)=>n.id+'-'+n.revision)
        if(this.more){ ListItem(){ Text('加载更多').padding(18).fontColor(PINE).onClick(()=>this.fetch(true)) } }
        if(this.busy){ ListItem(){ LoadingProgress().height(30).width(30) } }
        if(!this.busy&&!this.items.length){ ListItem(){ Text('暂无通知').fontColor(MUTED).padding(24) } }
      }.layoutWeight(1).width('100%')
    }.height('100%').width('100%').padding({left:16,right:16,top:44,bottom:26}).backgroundColor('#F0F5F3')
  }
}
