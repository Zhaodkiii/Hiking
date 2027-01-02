import { api } from './Api'
export const PINE = '#00634D'
export const INK = '#121614'
export const MUTE = '#808482'
export const MIST = '#F0F5F3'
export type Navigate = (route: string, id: string) => void
interface Plan {
  role: string
  visibility: string
  lifecycle: string
  meet_at: string
  ends_eta?: string
}
interface Page { items: Plan[], next_cursor?: string }

interface BadgeCount { badge:number }

async function refreshBadge(owner:string):Promise<void> {
  if (AppStorage.get<string>('badgeOwner') !== owner || !owner || api.guest) {
    AppStorage.setOrCreate('badgeOwner',owner)
    AppStorage.setOrCreate('chatBadge',0)
  }
  if (!owner || api.guest) return
  try {
    const inbox = JSON.parse(await api.get('hiking/map-chat/inbox/?limit=1&folder=main')) as BadgeCount
    if (owner === api.userId) AppStorage.setOrCreate('chatBadge',Math.max(0,inbox.badge))
  } catch (_) { /* Retain this account's latest count while offline. */ }
}

let tabsOwner = ''
let tabRequest = 0
export async function refreshTabs(): Promise<void> {
  const request = ++tabRequest
  const owner = api.userId
  refreshBadge(owner)
  if (tabsOwner !== owner || !owner || api.guest) {
    tabsOwner = owner
    AppStorage.setOrCreate('showTeams', false)
  }
  if (!owner || api.guest) return
  const seen = new Set<string>()
  let cursor = ''
  try {
    do {
      seen.add(cursor)
      const response = await api.get('hiking/me/plans/?view=home&scope=created_teams&limit=50' +
        (cursor ? '&cursor=' + encodeURIComponent(cursor) : ''))
      if (owner !== api.userId || request !== tabRequest) return
      const page = JSON.parse(response) as Page
      const active = page.items.some((p: Plan) => p.role === 'organizer' &&
        ['public','invite'].includes(p.visibility) &&
        ((p.lifecycle === 'scheduled' && Date.parse(p.meet_at) > Date.now()) ||
        (p.lifecycle === 'confirmed' && (!p.ends_eta || Date.parse(p.ends_eta) > Date.now()))))
      if (active) {
        AppStorage.setOrCreate('showTeams', true)
        return
      }
      cursor = page.next_cursor ?? ''
    } while (cursor && !seen.has(cursor))
    AppStorage.setOrCreate('showTeams', false)
  } catch (_) { /* The other tabs remain usable offline. */ }
}

@Component
export struct TrailTabs {
  @Prop selected: string = 'home'
  navigate: Navigate = () => {}
  @StorageProp('chatBadge') unread:number = 0
  @StorageProp('showTeams') teams: boolean = false

  private pixels(path:string):string {
    const ratio = this.getUIContext().vp2px(1)
    return path.replace(/[0-9]+/g,(v:string) => Number(v) < 2 ? v : String(Number(v) * ratio))
  }
  @Builder
  item(route: string, caption: string, path: string) {
    Column({space: 1}) {
      Stack({alignContent:Alignment.TopEnd}) {
      Path().commands(this.pixels(path)).width(30).height(25).stroke(Color.Transparent)
        .scale({ x: 0.84, y: 0.84 })
        .fill(this.selected === route ? PINE : INK)
        if (route === 'social' && this.unread > 0) {
          Text(this.unread > 99 ? '99+' : String(this.unread)).fontSize(11).fontWeight(FontWeight.Bold)
            .fontColor(Color.White).backgroundColor('#FF3B30').borderRadius(12).height(18).constraintSize({minWidth:18})
            .textAlign(TextAlign.Center).padding({left:4,right:4}).translate({x:12,y:-5})
        }
      }
      Text(caption).fontSize(10).fontWeight(FontWeight.Medium).fontColor(this.selected === route ? PINE : INK)
    }.layoutWeight(1).height(49).justifyContent(FlexAlign.Center)
    .backgroundColor(this.selected === route ? '#13000000' : Color.Transparent)
    .borderRadius(26).accessibilityText(caption).accessibilityGroup(true)
    .id('tab-' + route).onClick(() => {
      if (route !== this.selected) this.navigate(route, '')
    })
  }

  build() {
    Row() {
      this.item('home','首页','M1 12 L15 1 L29 12 L27 14 L15 5 L3 14 Z M5 14 L15 7 L25 14 V25 H18 V17 H12 V25 H5 Z')
      this.item('recording','徒步记录','M14 4 A3 3 0 1 0 20 4 A3 3 0 1 0 14 4 M8 5 L12 6 L10 14 L6 13 Z M13 7 L17 8 L20 12 H23 V15 H19 L16 12 L15 16 L20 23 L17 25 L12 18 L8 25 L5 24 L11 15 Z M23 8 H25 V26 H23 Z')
      if (this.teams || this.selected === 'teams') {
        this.item('teams','队伍','M4 8 A5 5 0 1 0 14 8 A5 5 0 1 0 4 8 M16 8 A5 5 0 1 0 26 8 A5 5 0 1 0 16 8 M0 24 Q0 10 12 15 Q16 17 17 24 Z M18 24 Q18 19 15 16 Q29 10 30 24 Z')
      }
      this.item('social','消息','M6 2 H18 Q22 2 22 6 V13 Q22 17 18 17 H12 L6 22 V17 Q1 17 1 13 V6 Q1 2 6 2 M23 7 Q30 7 30 12 V18 Q30 22 25 22 V26 L19 22 H14 Q12 22 12 19 H18 Q24 19 24 13 Z')
      this.item('profile','我的','M9 8 A6 6 0 1 0 21 8 A6 6 0 1 0 9 8 M4 24 C4 12 26 12 26 24 Z')
    }.width('90%').height(57).padding(4).borderRadius(35)
    .backgroundColor('#CFFFFFFF').backdropBlur(32).border({width:1,color:'#15000000'})
    .shadow({radius:14,color:'#16000000',offsetY:2}).margin({bottom:20})
  }
}

@Component
export struct NavTitle {
  @Prop title: string = ''
  back: () => void = () => {}
  build() {
    Stack({alignContent: Alignment.Start}) {
      Text(this.title).fontSize(17).fontWeight(FontWeight.Bold).width('100%').textAlign(TextAlign.Center)
      Button({type:ButtonType.Circle}) {
        Path().commands('M15.5 4 L7.5 12 L15.5 20').stroke(INK).strokeWidth('2.35px')
          .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).fill(Color.Transparent)
          .width('24px').height('24px').scale({x:vp2px(20)/24,y:vp2px(20)/24})
      }.backgroundColor('#65FFFFFF').backdropBlur(22).height(40).width(40).accessibilityText('返回')
        .border({width:0.5,color:'#32000000'}).onClick(this.back).id('back')
    }.width('100%').padding({left:15,right:15,top:51,bottom:8})
  }
}
