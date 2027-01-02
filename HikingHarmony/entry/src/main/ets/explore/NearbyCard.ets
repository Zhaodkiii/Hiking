import { api } from '../core/Api'
import { IM, errorLabel } from '../social/Common'
import { Glyph, ink, secondary } from './Components'

export interface MapTeam {
  lat:number
  lon:number
  title:string
  plan_id:string
  leader_name:string
  route_title?:string
  count:number
  max_people:number
  pending?:boolean
  sampled_at:string
  expires_at:string
  location_source?:string
}

interface MapJoin { plan_id:string, via_map:boolean, action:string }
interface Reply { status:string }

@Component
export struct NearbyCard {
  @Prop team:MapTeam
  @Prop available:boolean=true
  @StorageProp('hikingForeground') private foreground:boolean=true
  @State private status:string=''
  @State private busy:boolean=false
  @State private error:string=''
  @State private now:number=Date.now()
  private owner:string=''
  private poll:number=-1
  private request:number=0
  private checking:boolean=false
  enter:(id:string)=>void=()=>{}

  private waiting():boolean {
    return this.status==='pending'||(!this.status&&!!this.team.pending)
  }
  aboutToAppear():void {
    this.owner=api.userId
    this.poll=setInterval(()=>{
      if(!this.foreground)return
      this.now=Date.now()
      if(this.waiting()&&!this.busy&&!this.checking)this.run('status')
    },4000)
  }
  aboutToDisappear():void {
    this.request++
    clearInterval(this.poll)
  }
  private async run(action:string):Promise<void> {
    if(this.busy || !this.owner || this.owner!==api.userId)return
    if(action==='apply' && (!this.available||Date.parse(this.team.expires_at)<=Date.now()||
      Date.now()-Date.parse(this.team.sampled_at)>=1800000||this.team.count>=this.team.max_people))return
    const seq=++this.request
    this.checking=action==='status'
    this.busy=!this.checking
    const body:MapJoin={plan_id:this.team.plan_id,via_map:true,action:action}
    try{
      const result=JSON.parse(await api.post(IM+'plan-live/join/',JSON.stringify(body))) as Reply
      if(seq!==this.request||this.owner!==api.userId)return
      this.status=result.status
      this.error=''
    }catch(e){
      if(seq===this.request && this.owner===api.userId)this.error=errorLabel(e as Error)
    }finally{
      if(seq===this.request){this.busy=false;this.checking=false}
    }
  }
  private minutes():number {return Math.floor((this.now-Date.parse(this.team.sampled_at))/60000)}
  build(){
    Column({space:12}){
      Row({space:8}){
        Glyph({name:'teams',color:'#5856D6',diameter:20,filled:true})
        Text(this.team.title).fontSize(20).fontWeight(FontWeight.Bold).layoutWeight(1)
        Text(this.team.count+'/'+this.team.max_people+' 人').fontSize(16)
      }.width('100%')
      Text('队长 · '+this.team.leader_name).fontSize(17)
      if(this.team.route_title){Text(this.team.route_title).fontSize(16)}
      Row({space:8}){
        Glyph({name:'location',color:secondary,diameter:17})
        Text(this.team.location_source==='member'?'队员大致位置':'队长大致位置').fontColor(secondary)
        if(this.minutes()>=2){Text(this.minutes()+' 分钟前更新').fontColor(secondary).fontSize(14)}
      }
      Text('入队后可查看队友共享的位置。你的位置默认不共享。').fontSize(13).fontColor(secondary)
      if(this.error){Text(this.error).fontSize(13).fontColor('#C8413C')}
      if(this.status==='member'){
        Text('已加入队伍')
        Button('进入队伍').backgroundColor(ink).onClick(()=>{if(this.owner===api.userId)this.enter(this.team.plan_id)})
      }else if(this.waiting()){
        Text('已申请，等待队长同意').fontWeight(FontWeight.Bold)
        Button('撤回申请').fontColor(ink).backgroundColor('#14005D44').onClick(()=>this.run('withdraw'))
      }else if(!this.available){
        Text('队伍已移出附近地图').fontColor(secondary)
      }else{
        if(this.status==='rejected'){Text('队长未通过本次申请').fontColor(secondary)}
        Button(this.team.count>=this.team.max_people?'队伍已满':'申请加入')
          .width('100%').height(48).backgroundColor(ink).enabled(this.team.count<this.team.max_people)
          .onClick(()=>this.run('apply')).id('team.map.apply')
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding({top:10,bottom:18}).enabled(!this.busy)
  }
}
