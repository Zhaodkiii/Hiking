import { api } from '../core/Api'
import { IM, uuid, errorLabel } from '../social/Common'
import { LineIcon } from '../core/LineIcon'
import { Character, Look, thumbnails, normalized } from '../profile/Character'
import { Glyph as Walk } from '../recording/Shared'
import { Navigate, Place } from './Models'
import { ink, secondary, say } from './Components'

interface Listing {
  id:string
  day:string
  departure?:string
  title:string
  size:number
  capacity:number
  member:boolean
  member_looks?:(Look|null)[]
}
interface Solo {
  id:string
  name:string
  day:string
  departure?:string
  note:string
  route_id?:string
  route?:string
  mine:boolean
  visible:boolean
  invites:boolean
  revision:number
  look?:Look
}
interface Option { id:string, title:string }
interface Day { day:string, count:number, my_pair?:Object }
interface Calendar { teams:Listing[], people:Solo[], routes:Option[], days:Day[] }
interface Contact { token:string }
interface Direct { room_id:string }
class Visit {
  team?:Listing
  solo?:Solo
  id:string
  date:string
  time:string
  title:string
  cast:(Look|null)[]
  constructor(team?:Listing,solo?:Solo) {
    this.team = team
    this.solo = solo
    this.id = team?.id || solo?.id || ''
    this.date = team?.day || solo?.day || ''
    this.time = (team?.departure || solo?.departure || '').slice(0,5)
    this.title = team?.title || solo?.name || ''
    this.cast = team ? (team.member_looks ?? new Array<Look|null>(Math.max(1,team.size)).fill(null)).slice(0,3) : [solo?.look ?? null]
  }
  label():string {
    const day = ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'][new Date(this.date+'T12:00:00+08:00').getUTCDay()]
    return day + ' ' + (this.time || '待定')
  }
  sortKey():string { return this.date + (this.time || '99') + this.id }
}

function dateKey(delta:number = 0):string {
  return new Date(Date.now() + (delta*24+8)*3600000).toISOString().slice(0,10)
}

@Component
export struct Outings {
  @Prop place:Place
  navigate:Navigate = () => {}
  @State private visits:Visit[] = []
  @State private date:string = ''
  @State private error:string = ''
  @State private loading:boolean = false
  @State private sheet:boolean = false
  @State private action:string = ''
  @State private selected?:Solo = undefined
  @State private note:string = ''
  @State private depart:string = ''
  @State private destinationDate:string = ''
  @State private publish:boolean = true
  @State private invite:boolean = true
  @State private routeKey:string = ''
  @State private calendar?:Calendar = undefined
  @State private waiting:boolean = false
  @State private warning:string = ''
  @State private filter:number = 0
  private generation:number = 0
  private owner:string = api.userId
  private last:string = ''
  private operationKey:string = ''
  private formal:boolean = !!api.token && !api.guest

  aboutToAppear():void { this.refresh() }
  aboutToDisappear():void { this.generation++; this.owner = '' }
  private async query(day:string,count:number):Promise<Calendar> {
    return JSON.parse(await api.get('hiking/outings/calendar/?destination_id=' + this.place.id +
      '&day=' + day + '&days=' + count + '&plaza=true')) as Calendar
  }
  private async refresh():Promise<void> {
    const generation = ++this.generation
    this.loading = true
    this.error = ''
    try {
      const data = await this.query(this.date || dateKey(),this.date ? 1 : 7)
      if (generation !== this.generation || this.owner !== api.userId) return
      const rows = data.teams.map((t:Listing) => new Visit(t))
      for (const p of data.people) if (p.visible || p.mine) rows.push(new Visit(undefined,p))
      this.visits = rows.sort((a:Visit,b:Visit) => a.sortKey().localeCompare(b.sortKey()))
    } catch (_) {
      if (generation === this.generation) this.error = '同行名单加载失败，点击重试'
    } finally {
      if (generation === this.generation) this.loading = false
    }
  }
  private selectDate(day:string):void {
    this.date = day
    this.visits = []
    this.refresh()
  }
  private pickDate(form:boolean):void {
    const value = (form ? this.destinationDate : this.date) || dateKey()
    this.getUIContext().showDatePickerDialog({
      start:new Date(dateKey()+'T00:00:00'),end:new Date(dateKey(366)+'T23:59:59'),selected:new Date(value+'T12:00:00'),
      onAccept:(v:DatePickerResult) => {
        const key = new Date(Date.UTC(v.year!,v.month!,v.day!)).toISOString().slice(0,10)
        if (form) this.editDay(key)
        else this.selectDate(key)
      }
    })
  }
  private async editDay(day:string):Promise<void> {
    this.destinationDate = day
    this.calendar = undefined
    this.warning = ''
    try {
      const result = await this.query(day,1)
      if (this.destinationDate === day && this.owner === api.userId) this.calendar = result
    } catch (_) {
      if (this.destinationDate === day) this.warning = '未能读取同行名单，请重新选择日期'
    }
  }
  private open(action:string,p?:Solo):void {
    if (action !== 'list' && !this.formal) { this.navigate('login',''); return }
    this.selected = p
    this.action = action
    this.filter = 0
    this.note = p?.note ?? ''
    this.publish = p?.visible ?? true
    this.invite = p?.invites ?? true
    this.depart = p?.departure?.slice(0,5) || ''
    this.routeKey = p?.route_id ?? ''
    this.warning = ''
    if (action === 'edit') this.editDay(p?.day || this.date || dateKey())
    this.sheet = true
  }
  private go(route:string,id:string):void {
    this.sheet = false
    this.navigate(route,id)
  }
  private show(v:Visit):void {
    if (v.team) this.go('team',v.id)
    else if (v.solo) this.open(v.solo.mine ? 'edit' : 'person',v.solo)
  }
  private canSignUp():boolean {
    if (!this.calendar) return false
    const day = this.calendar.days.find((d:Day) => d.day === this.destinationDate)
    return !day?.my_pair && !this.calendar.teams.some((t:Listing) => t.member) &&
      !this.calendar.people.some((p:Solo) => p.mine && this.selected?.id !== p.id)
  }
  private confirm(remove:boolean):void {
    const p = this.selected
    if (!p || (!remove && this.destinationDate === p.day && this.depart === (p.departure || '').slice(0,5) &&
      this.routeKey === (p.route_id ?? '') && (!p.invites || (this.publish && this.invite)))) {
      this.submit(remove)
      return
    }
    AlertDialog.show({message:this.place.name + ' · ' + p.day,title:remove ? '取消单人出行？' : '相关待处理邀请将失效，继续保存？',
      primaryButton:{value:'返回',action:() => {}},
      secondaryButton:{value:remove ? '取消出行' : '保存修改',action:() => { this.submit(remove) }}})
  }
  private async submit(remove:boolean):Promise<void> {
    if (this.waiting || !this.formal || api.userId !== this.owner) return
    const person = this.selected
    if (person && !person.mine) return
    if (!remove && !this.canSignUp()) return
    const body = remove ? JSON.stringify({id:person?.id,revision:person?.revision}) :
      JSON.stringify({id:person?.id,revision:person?.revision,destination_id:this.place.id,day:this.destinationDate,
        departure:this.depart || undefined,route_id:this.routeKey || undefined,note:this.note,
        visible:this.publish,invites:this.publish && this.invite})
    if (this.last !== body) { this.last = body; this.operationKey = uuid() }
    this.warning = ''
    this.waiting = true
    try {
      await api.post('hiking/outings/' + (remove ? 'cancel/' : 'solo/'),body,this.operationKey)
      if (this.owner !== api.userId) return
      this.last = ''
      this.sheet = false
      say(remove ? '已取消单人出行' : '出行已保存')
      this.selectDate(remove ? (person?.day ?? '') : this.destinationDate)
    } catch (e) { this.warning = errorLabel(e as Error) }
    finally { this.waiting = false }
  }
  private async chat(p:Solo):Promise<void> {
    if (this.waiting || !this.formal || api.userId !== this.owner || p.mine) return
    this.waiting = true
    try {
      const contact = JSON.parse(await api.post('hiking/outings/contact/',JSON.stringify({id:p.id}))) as Contact
      if (!contact.token || this.owner !== api.userId) return
      const room = JSON.parse(await api.post(IM+'direct/',JSON.stringify({contact_token:contact.token}))) as Direct
      if (room.room_id && this.sheet && this.owner === api.userId) this.go('chat',room.room_id)
    } catch (e) { this.warning = errorLabel(e as Error) }
    finally { this.waiting = false }
  }
  @Builder
  private dates() {
    Menu() {
      MenuItem({content:'未来 7 天'}).onClick(() => this.selectDate(''))
      MenuItem({content:'今天'}).onClick(() => this.selectDate(dateKey()))
      MenuItem({content:'指定日期…'}).onClick(() => this.pickDate(false))
    }
  }
  @Builder
  private options() {
    Menu() {
      MenuItem({content:'暂不指定'}).onClick(() => { this.routeKey = '' })
      ForEach(this.calendar?.routes ?? [],(r:Option) => {
        MenuItem({content:r.title}).onClick(() => { this.routeKey = r.id })
      })
    }
  }
  @Builder
  private edit() {
    Column({space:14}) {
      Row() {
        Text('出发日期').layoutWeight(1)
        Text(this.destinationDate+'  ›').fontColor(ink).onClick(() => this.pickDate(true))
      }
      if (this.calendar) {
        if (this.canSignUp()) {
          Row() {
            Text('出发时间').layoutWeight(1)
            Text((this.depart || '待定')+'  ›').fontColor(ink).onClick(() => {
              this.getUIContext().showTimePickerDialog({selected:new Date(dateKey()+'T'+(this.depart || '08:00')+':00'),
                useMilitaryTime:true,onAccept:(v:TimePickerResult) => {
                  this.depart = String(v.hour!).padStart(2,'0')+':'+String(v.minute!).padStart(2,'0')
                }})
            })
            if (this.depart) { Text('清除').margin({left:16}).fontColor(secondary).onClick(() => { this.depart = '' }) }
          }
          Row() {
            Text('线路').layoutWeight(1)
            Text((this.calendar.routes.find((r:Option) => r.id === this.routeKey)?.title || '暂不指定')+'  ›')
              .fontColor(ink).bindMenu(this.options)
          }
          TextArea({text:this.note,placeholder:'出行备注'}).height(72).maxLength(200).onChange((s:string) => { this.note = s })
          Row() {
            Text('公开单人登记').layoutWeight(1)
            Toggle({type:ToggleType.Switch,isOn:this.publish}).selectedColor(ink).onChange((v:boolean) => { this.publish = v })
          }
          if (this.publish) {
            Row() {
              Text('接受同行邀请').layoutWeight(1)
              Toggle({type:ToggleType.Switch,isOn:this.invite}).selectedColor(ink).onChange((v:boolean) => { this.invite = v })
            }
          }
          Text(this.publish ? '公开后，登录用户可以查看你的行程并私聊。' : '仅自己可见，只计入预计人数。')
            .fontSize(13).fontColor(secondary)
          Button(this.selected ? '保存修改' : '单人前往').backgroundColor(ink).width('100%').onClick(() => this.confirm(false))
        } else { Text('当天已有同行安排，可以到我的计划查看。').fontColor(secondary).onClick(() => this.go('plans','')) }
        if (!this.selected) {
          Button('发起计划').fontColor(ink).backgroundColor('#E1F6E6').width('100%').onClick(() => this.go('newPlan',this.place.id))
        } else {
          Text('取消出行').fontColor(Color.Red).padding(10).onClick(() => this.confirm(true))
        }
      } else if (!this.warning) { LoadingProgress().width(32).height(32) }
    }.width('100%').enabled(!this.waiting)
  }
  @Builder
  private panel() {
    Scroll() {
      Column({space:16}) {
        Row() {
          Text(this.action === 'list' ? '全部同行' : this.action === 'person' ? '出行详情' :
            this.selected ? '编辑出行' : '约伴').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
          Text('关闭').fontColor(ink).padding(10).onClick(() => { if (!this.waiting) this.sheet = false })
        }
        Text(this.place.name).fontColor(secondary)
        if (this.action === 'list') {
          Row() {
            ForEach(['全部','队伍','单人'],(s:string,i:number) => {
              Text(s).layoutWeight(1).height(36).fontColor(i === this.filter ? Color.White : ink)
                .textAlign(TextAlign.Center).backgroundColor(i === this.filter ? ink : '#F0F5F1').borderRadius(19)
                .onClick(() => { this.filter = i })
            })
          }
          ForEach(this.visits.filter((v:Visit) => !this.filter || (this.filter === 1 ? !!v.team : !!v.solo)),(v:Visit) => {
            Row() {
              Text(v.title).fontWeight(FontWeight.Bold).layoutWeight(1)
              Text(v.date.slice(5)+'  '+v.label()+' ›').fontColor(secondary)
            }.height(46).onClick(() => this.show(v))
          },(v:Visit) => v.id)
        } else if (this.action === 'person' && this.selected) {
          Text(this.selected.name).fontSize(25).fontWeight(FontWeight.Bold)
          Text(this.selected.day+' · '+(this.selected.departure?.slice(0,5) || '待定'))
          if (this.selected.route) { Text(this.selected.route) }
          if (this.selected.note) { Text(this.selected.note).fontColor(secondary) }
          Button(this.selected.invites ? '聊聊并邀同行' : '聊一聊').backgroundColor(ink).width('100%')
            .enabled(!this.waiting).onClick(() => { if(this.selected) this.chat(this.selected) })
        } else if (this.action === 'edit') { this.edit() }
        if (this.waiting) { LoadingProgress().height(24).width(24) }
        if (this.warning) { Text(this.warning).fontColor('#A93838') }
      }.width('100%').padding(22).alignItems(HorizontalAlign.Start)
    }.align(Alignment.Top).width('100%').height('100%')
  }
  @Builder
  private cast(v:Visit,idx:number) {
    Stack({alignContent:Alignment.Bottom}) {
      ForEach(v.cast,(look:Look|null,i:number) => {
        Stack({alignContent:Alignment.Bottom}) {
          Ellipse().width(26).height(4).fill('#17000000').margin({bottom:4})
          if (look) {
            if (!idx && !i) {
              Character({look:normalized(look),yaw:-12}).height(v.cast.length === 3 ? 67 : 76).width(59)
            } else {
              Image(thumbnails[normalized(look).style]).height(v.cast.length === 3 ? 67 : 76).width(59).objectFit(ImageFit.Contain)
            }
          } else { Walk({type:'walk',side:38,color:'#B8B8BC'}) }
        }.translate({x:(i-(v.cast.length-1)/2)*(v.cast.length === 3 ? 31.5 : 35.7)})
      },(_look:Look|null,i:number) => String(i))
    }.height(76).width(116)
  }
  @Builder
  private trail(idx:number) {
    Stack() {
      Path().commands(idx+1 === this.visits.length ? 'M0 10Q29 15 58 10' :
        idx === 0 ? 'M9 10Q29 15 58 10Q87 5 116 10' : 'M0 10Q29 15 58 10Q87 5 116 10')
        .width('116px').height('20px').stroke('#8C30CC62').strokeWidth('1.3px').strokeDashArray(['4px','4px'])
        .fill(Color.Transparent).scale({x:vp2px(1),y:vp2px(1)})
      Row().width(10).height(10).borderRadius(5).backgroundColor(Color.White).border({color:ink,width:1.8})
      if (!idx) {
        Path().commands('M1 1H13V9H3V15H1Z').stroke(Color.Transparent).width('14px').height('16px').fill('#30C25B')
          .scale({x:vp2px(1),y:vp2px(1)}).translate({x:-48,y:-5})
      }
    }.width(116).height(20)
  }
  private summary():string {
    const teams = this.visits.filter((v:Visit) => !!v.team).length
    return teams + ' 支队伍' + (!this.formal && teams === this.visits.length ? '' : ' · '+(this.visits.length-teams)+' 人') + '  ›'
  }
  build() {
    Column() {
      Row() {
        Text('找同行').fontSize(27).fontWeight(FontWeight.Bold)
        Blank()
        Text('＋ 约伴').fontSize(17).fontWeight(FontWeight.Bold).fontColor('#006F3E')
          .padding({top:7,bottom:7,left:16,right:16}).borderRadius(22).backgroundColor('#E1F6E6')
          .onClick(() => this.open('edit')).id('place.create')
      }.width('100%')
      Row() {
        Row({space:6}) {
          LineIcon({name:'plans',side:16,tint:'#006F3E'})
          Text((this.date ? this.date.slice(5).replace('-','月')+'日' : '未来 7 天') + ' ﹀')
            .fontColor('#006F3E').fontWeight(FontWeight.Bold).fontSize(15)
        }.bindMenu(this.dates).height(44).id('plaza.date')
        Blank()
        if (this.visits.length) {
          Text(this.summary()).fontSize(15).fontColor(secondary).onClick(() => this.open('list')).id('timeline.all')
        }
      }.height(62).width('100%')
      if (this.error) {
        Text(this.error).fontColor(secondary).height(70).onClick(() => this.refresh())
      } else if (this.loading && !this.visits.length) {
        LoadingProgress().width(36).height(90)
      } else if (!this.visits.length) {
        Column({space:10}) {
          Text(this.formal ? '还没有公开约伴' : '暂无公开队伍').fontWeight(FontWeight.Bold)
          Button(this.formal ? '＋ 发起约伴' : '登录查看同行').backgroundColor(ink).onClick(() => this.open('edit'))
        }.padding(14).width('100%').backgroundColor('#EFF7EF').borderRadius(20)
      } else {
        Scroll() {
          Row() {
            ForEach(this.visits,(v:Visit,i:number) => {
              Column({space:3}) {
                this.cast(v,i)
                this.trail(i)
                Row({space:4}) {
                  Text(v.title).fontSize(15).fontWeight(FontWeight.Medium).maxLines(1).textOverflow({overflow:TextOverflow.Ellipsis})
                    .constraintSize({maxWidth:82})
                  if (v.team) { Text(v.team.size+'/'+v.team.capacity).fontColor(ink).fontSize(14) }
                  else if (v.solo?.mine) { Text('我').fontColor(ink).fontSize(14) }
                }
                Text(v.label()).fontSize(13).fontColor(secondary)
              }.width(116).onClick(() => this.show(v)).id('timeline.select.'+i)
            },(v:Visit) => JSON.stringify(v))
          }
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
      }
    }.width('100%').margin({top:18}).bindSheet($$this.sheet,this.panel(),{height:SheetSize.LARGE})
  }
}
