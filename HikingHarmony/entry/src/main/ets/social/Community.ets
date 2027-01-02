import { api } from '../core/Api'
import { Trail } from '../explore/Models'
import { RouteRow } from '../explore/Components'
import { IM, PINE, MUTED, BLUE, Header, Navigate, Portrait, encode, errorLabel } from './Common'

interface DirectRequest { contact_id:string }
interface ProfileReport { category:string, target:string, reason:string }

interface Creator {
  public_id: string
  nickname: string
  bio: string
  verified: boolean
  following: boolean
  follows_me: boolean
  is_mutual: boolean
  is_self: boolean
  contact_id?: string
  avatar_url?: string
  avatar_look?: AvatarLook
  route_count: number
}
interface AvatarLook { style:number }
interface Recommended { items: Creator[] }
interface PublicProfile { profile: Creator; items: Trail[]; next_cursor?: string }
interface Direct { room_id:string }

@Component
export struct Community {
  @Prop target:string=''
  navigate:Navigate=()=>{}
  @State people:Creator[]=[]
  @State author?:Creator=undefined
  @State trails:Trail[]=[]
  @State nextPage:string=''
  @State issue:string=''
  @State working:boolean=false
  @State report:boolean=false
  @State category:number=0
  @State reason:string=''

  aboutToAppear():void {this.fetch()}
  private async fetch(more:boolean=false):Promise<void>{
    this.working=true
    try {
      if(!this.target){
        this.people=(JSON.parse(await api.get('hiking/creators/recommended/')) as Recommended).items
      } else {
        const data=JSON.parse(await api.get('hiking/profiles/'+this.target+'/'+
          (more?'?cursor='+encodeURIComponent(this.nextPage):''))) as PublicProfile
        this.author=data.profile
        this.trails=more?this.trails.concat(data.items):data.items
        this.nextPage=data.next_cursor || ''
      }
      this.issue=''
    } catch(e){
      this.author=undefined
      this.trails=[]
      this.issue=errorLabel(e as Error)
    } finally {
      this.working=false
    }
  }
  private async action(p:Creator,key:string):Promise<void>{
    if(!api.token||api.guest){this.navigate('login','');return}
    if(this.working)return
    this.working=true
    try{
      if(key==='follow'){
        const url='hiking/profiles/'+p.public_id+'/follow/'
        if(p.following) await api.delete(url)
        else await api.put(url,'{}')
        await this.fetch()
      } else if(key==='chat'&&p.is_mutual&&p.contact_id){
        const r=JSON.parse(await api.post(IM+'direct/',encode<DirectRequest>({contact_id:p.contact_id}))) as Direct
        this.navigate('chat',r.room_id)
      } else if(key==='report'){
        await api.post('hiking/reports/',encode<ProfileReport>({category:['profile','nickname','avatar','bio'][this.category],
          target:p.public_id,reason:this.reason.trim()}))
        this.report=false
        this.reason=''
        this.getUIContext().getPromptAction().showToast({message:'举报已提交'})
      }
    }catch(e){
      this.issue=errorLabel(e as Error)
    }finally{
      this.working=false
    }
  }
  @Builder
  private profile(p:Creator){
    Column({space:14}){
      Image($r('app.media.meadow')).width('100%').height(165).objectFit(ImageFit.Cover)
      Row({space:8}){
        Portrait({name:p.nickname,url:p.avatar_url||'',diameter:76})
        Blank()
        if(!p.is_self&&p.public_id!=='demo'){
          Button(p.is_mutual?'互相关注':p.following?'已关注':p.follows_me?'回关':'＋ 关注')
            .fontColor(PINE).backgroundColor('#E7EEE8').onClick(()=>this.action(p,'follow'))
          if(p.is_mutual&&p.contact_id){
            Button('私聊').backgroundColor(BLUE).onClick(()=>this.action(p,'chat'))
          }
        }
      }.padding({left:20,right:20}).margin({top:-50})
      Text(p.nickname+(p.verified?' ✓':'')).fontSize(23).fontWeight(FontWeight.Bold).padding({left:20})
      Text(p.bio || '已公开 '+p.route_count+' 条线路').fontColor(MUTED).padding({left:20,right:20})
      if(this.report){
        Row({space:14}){
          ForEach(['主页','昵称','头像','简介'],(s:string,i:number)=>{
            Text(s).fontColor(this.category===i?PINE:MUTED).onClick(()=>this.category=i)
          })
        }.padding({left:20})
        TextInput({text:this.reason,placeholder:'举报原因'}).maxLength(500).onChange((s:string)=>this.reason=s)
        Button('提交举报').enabled(!!this.reason.trim()&&!this.working).onClick(()=>this.action(p,'report'))
      }
      Text('公开线路').fontSize(18).fontWeight(FontWeight.Bold).padding(20)
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
  build(){
    Column(){
      Header({title:this.target?'公开主页':'推荐创作者',back:()=>this.navigate('back',''),
        glyph:this.author&&!this.author.is_self&&this.target!=='demo'?'⚑':'',action:()=>this.report=!this.report})
      if(this.issue){Text(this.issue+' · 重试').padding(16).fontColor('#AE4B39').onClick(()=>this.fetch())}
      List({space:12}){
        if(this.author){ListItem(){Column(){this.profile(this.author)}}}
        ForEach(this.people,(p:Creator)=>{
          ListItem(){
            Row({space:12}){
              Portrait({name:p.nickname,url:p.avatar_url||'',diameter:56})
              Column({space:5}){
                Text(p.nickname).fontWeight(FontWeight.Bold)
                Text(p.route_count+' 条线路').fontSize(14).fontColor(MUTED)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Text('›').fontColor(MUTED).fontSize(23)
            }.padding({left:18,right:18,top:10,bottom:10}).onClick(()=>this.navigate('people',p.public_id))
          }
        },(p:Creator)=>p.public_id)
        ForEach(this.trails,(trail:Trail,i:number)=>{
          ListItem(){RouteRow({trail:trail,index:i,navigate:this.navigate})}
        },(trail:Trail)=>trail.version_id)
        if(!this.trails.length&&!this.people.length&&!this.working&&!this.issue){
          ListItem(){Text(this.target?'暂无公开线路':'暂无推荐创作者').fontColor(MUTED).padding(22)}
        }
        if(this.working){ListItem(){LoadingProgress().width(32).height(32)}}
        if(this.nextPage){ListItem(){Text('加载更多').fontColor(PINE).padding(16).onClick(()=>this.fetch(true))}}
      }.layoutWeight(1).width('100%')
    }.width('100%').height('100%').padding({top:44,bottom:18})
  }
}

@Component
export struct RecommendedHikers {
  navigate:Navigate=()=>{}
  @State items:Creator[]=[]
  async aboutToAppear():Promise<void> {
    const owner = api.userId
    try {
      const data = JSON.parse(await api.get('hiking/creators/recommended/')) as Recommended
      if (owner === api.userId) this.items = data.items
    } catch (_) { /* Suggestions are optional when offline. */ }
  }
  build() {
    if (this.items.length) {
      Column({space:12}) {
        Text('推荐创作者').fontWeight(FontWeight.Bold).fontSize(17)
        Scroll() {
          Row({space:18}) {
            ForEach(this.items,(p:Creator) => {
              Column({space:5}) {
                Portrait({url:p.avatar_url||'',name:p.nickname,diameter:54,lookIndex:p.avatar_look?.style ?? -1})
                Text(p.nickname).fontWeight(FontWeight.Bold).fontSize(13).maxLines(1)
                Text(p.route_count+' 条线路').fontColor(MUTED).fontSize(12)
              }.width(94).onClick(() => this.navigate('people',p.public_id))
            },(p:Creator) => p.public_id)
          }
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      }.alignItems(HorizontalAlign.Start).width('100%')
    }
  }
}
