import { liveBack } from '../explore/PlaceView'
import { routeBack } from '../explore/RouteView'
import { KeyboardAvoidMode } from '@kit.ArkUI'
import { loadMapProvider } from '../core/MapProvider'
import { Identity, identityBack } from "../auth/Identity"
import { Settings } from "../profile/Settings"
import { NoticeSettings } from "../social/NoticeSettings"
import { Profile } from "../profile/Profile"
import { Wardrobe } from "../profile/Wardrobe"
import { common } from "@kit.AbilityKit"
import { api } from '../core/Api'
import { refreshTabs, Navigate } from '../core/Theme'
import { Login, loginBack } from '../auth/Login'
import { Explore, browseBack } from '../explore/Explore'
import { Social, socialBack } from '../social/Social'
import { Recording, recordingBack } from '../recording/Recording'

const tabs: string[] = ['home', 'profile', 'teams', 'social']
const maps: string[] = ['home','place','route','live','favorites','offline']
const messages: string[] = ['social','chat','teamChat','teams','team','plans','newPlan','people','notices',
  'editPlan','findTeams','requests','savedMessages','contacts','outings','applications','briefing',
  'invites','joinTeam','blocks','privacyChat','scheduled','reportCases','noticeCenter','roomPolicy']

class Page {
  route: string
  id: string
  constructor(route: string, id: string = '') {
    this.route = route
    this.id = id
  }
}

@Entry
@Component
struct Index {
  @State route: string = 'home'
  @State target: string = ''
  @State revision: number = 0
  @State ready: boolean = false
  @State modal: boolean = false
  private stack: Page[] = []
  private entering:string='initial'
  private entrance():TransitionEffect {
    if (this.entering==='initial')return TransitionEffect.IDENTITY
    const start=this.entering==='tab'?TransitionEffect.OPACITY:
      this.entering==='back'?TransitionEffect.translate({x:'-12%'}).combine(TransitionEffect.opacity(0.75)):
      this.entering==='map'?TransitionEffect.scale({x:0.98,y:0.98}).combine(TransitionEffect.OPACITY):
      this.entering==='sheet'?TransitionEffect.move(TransitionEdge.BOTTOM):TransitionEffect.move(TransitionEdge.END)
    return TransitionEffect.asymmetric(start.animation({duration:this.entering==='tab'?120:250,curve:Curve.EaseOut}),
      TransitionEffect.IDENTITY)
  }
  private navigate: Navigate = (r:string, id:string) => { this.open(r,id) }

  async aboutToAppear(): Promise<void> {
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE)
    try {
      loadMapProvider(getContext(this) as common.UIAbilityContext)
      await api.init()
      refreshTabs()
    } catch (_) {
      console.warn('无法读取系统凭据，登录时将重试')
    }
    this.ready = true
  }

  onPageHide(): void { AppStorage.setOrCreate("hikingForeground", false) }
  onPageShow(): void { AppStorage.setOrCreate("hikingForeground", true) }

  onBackPress(): boolean {
    if (this.modal && loginBack()) return true
    if (!this.modal && this.route === 'home' && browseBack()) return true
    if (!this.modal && this.route === 'identity' && identityBack()) return true
    if (!this.modal && this.route === 'live' && liveBack()) return true
    if (!this.modal && this.route === 'route' && routeBack()) return true
    if (!this.modal && socialBack()) return true
    if (!this.modal && ["recording","history","cloud"].includes(this.route) && recordingBack()) return true
    if (this.modal || this.stack.length || this.route !== 'home') {
      this.open('back','')
      return true
    }
    return false
  }

  private open(route:string, id:string):void {
    if (route === 'terms' || route === 'privacyPolicy') {
      (getContext(this) as common.UIAbilityContext).openLink('https://dreamwhale.top/legal/' + (route === 'terms' ? 'terms/' : 'privacy/'))
        .catch(() => { this.getUIContext().getPromptAction().showToast({message:'无法打开链接'}) })
      return
    }
    if (route === 'login') {
      this.modal = true
      return
    }
    if (this.modal && (route === 'back' || route === 'signedIn')) {
      this.modal = false
      if (route === 'signedIn') {
        this.revision++
        refreshTabs()
      }
      return
    }
    let page = new Page(route,id)
    if (route === 'back') page = this.stack.pop() ?? new Page('home')
    else if (route === 'signedOut') {
      this.stack = []
      page = new Page('profile')
      refreshTabs()
    } else if (tabs.includes(route) && !id) {
      this.stack = []
      refreshTabs()
    } else {
      this.stack.push(new Page(this.route,this.target))
    }
    this.entering=route==='back'?(this.route==='live'?'map':'back'):tabs.includes(route)?'tab':
      route==='recording'?'sheet':route==='live'?'map':'push'
    this.target = page.id
    this.route = page.route
    this.revision++
  }

  build() {
    Stack({alignContent:Alignment.Bottom}) {
      if (this.ready) {
        ForEach([this.revision], (rev:number) => {
          Stack({alignContent:Alignment.Bottom}){
            if (maps.includes(this.route)) {
              Explore({revision:rev, route:this.route, targetId:this.target, navigate:this.navigate})
            } else if (this.route === 'recording' || this.route === 'history' || this.route === 'cloud') {
              Recording({revision:rev, historyId:this.route === 'history' ? this.target : '', routeId:this.route === 'history' ? 'history' : this.route === 'cloud' ? 'cloud' : this.target, navigate:this.navigate})
            } else if (this.route === "wardrobe") {
              Wardrobe({navigate:this.navigate})
            } else if (["profile","edit","publicProfile"].includes(this.route)) {
              Profile({route:this.route,navigate:this.navigate})
            } else if (this.route === "notification") {
              NoticeSettings({navigate:this.navigate})
            } else if (["settings","privacy","storage","location","about"].includes(this.route)) {
              Settings({route:this.route,navigate:this.navigate})
            } else if (this.route === "identity") {
              Identity({navigate:this.navigate})
            } else if (messages.includes(this.route)) {
              Social({revision:rev, route:this.route, targetId:this.target, navigate:this.navigate})
            }
          }.width('100%').height('100%').transition(this.entrance())
        }, (rev:number) => String(rev))
      } else { LoadingProgress().align(Alignment.Center) }
      if (this.modal) {
        Column().width('100%').height('100%').backgroundColor('#55000000').backdropBlur(12)
          .onClick(() => this.open('back',''))
        Login({navigate:this.navigate})
      }
    }.height('100%').width('100%').backgroundColor(Color.White)
  }
}
