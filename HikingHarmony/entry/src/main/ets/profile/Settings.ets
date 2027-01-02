import { profileScale } from './ProfileMetrics'
import { MAP_INFO, readMapPolicy, chooseMap } from '../core/MapProvider'
import { LineIcon } from '../core/LineIcon'
import { abilityAccessCtrl, common, bundleManager } from '@kit.AbilityKit'
import { geoLocationManager } from '@kit.LocationKit'
import { notificationManager } from '@kit.NotificationKit'
import { preferences } from '@kit.ArkData'
import { api, publicRegions } from '../core/Api'
import { Navigate, PINE, MUTE, MIST, NavTitle } from '../core/Theme'
import { Hike, session } from '../recording/Session'
import { cacheLabels, fileSize, totalSize, inspectCategory, offlineBytes } from './Storage'

const ACCENT:string = '#06633B'
const titles: Record<string,string> = {
  'settings':'设置', 'privacy':'隐私设置', 'location':'定位与隐私', 'storage':'存储空间', 'about':'关于 在路上'
}

@Component
export struct Settings {
  @StorageProp('hiking.map.provider') private provider:string = 'native'
  @State private unit:number = 1
  @Prop route:string = 'settings'
  navigate: Navigate = () => {}
  @State locationLabel:string = '未授权'
  @State notifications:string = '未询问'
  @State sizes:number[] = [0,0,0,0]
  @State selected:boolean[] = [true,true,true,true]
  @State downloads:number = 0
  @State scanning:boolean = false
  @State cleaning:boolean = false
  @State completed:number = 0
  @State total:number = 0
  @State hint:string = ''
  @State cleared:string = ''
  @State waiting:number = 0
  @State cloudStatus:string = '未登录'
  @State debugMode:boolean = false
  @StorageProp('hikingForeground') @Watch('inspect') front:boolean = true
  private cancelled:boolean = false
  private disposed:boolean = false

  aboutToAppear():void {
    this.disposed = false
    this.inspect()
  }
  aboutToDisappear():void {
    this.disposed = true
    this.cancelled = true
  }
  private async inspect():Promise<void> {
    if (!this.front || this.disposed) return
    const context = getContext(this) as common.UIAbilityContext
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION).appInfo
      this.debugMode = info.debug
      const mgr = abilityAccessCtrl.createAtManager()
      if (mgr.checkAccessTokenSync(info.accessTokenId,'ohos.permission.LOCATION_IN_BACKGROUND') === 0) this.locationLabel = '始终允许'
      else if (mgr.checkAccessTokenSync(info.accessTokenId,'ohos.permission.LOCATION') === 0) this.locationLabel = '使用期间'
      else if (mgr.checkAccessTokenSync(info.accessTokenId,'ohos.permission.APPROXIMATELY_LOCATION') === 0) this.locationLabel = '大致位置'
      else this.locationLabel = '未授权'
    } catch (_) { this.locationLabel = '暂不可用' }
    if (this.route === 'location' || this.route === 'settings') {
      try {
        if (geoLocationManager.isLocationEnabled() === false) this.locationLabel = '系统定位已关闭'
      } catch (_) { /* Keep the permission label if the location switch is unavailable. */ }
    }
    if (this.route !== 'settings' && this.route !== 'storage') return
    this.scan()
    try {
      session.attach(context)
      const since = session.sync.since
      this.waiting = since ? session.history().filter((h:Hike) => !h.imported && h.owner === api.userId &&
        h.start >= since && (!h.cloudRevision || h.reviewPending)).length : 0
      this.cloudStatus = !api.token || api.guest ? '未登录' : !since ? '已关闭' :
        this.waiting ? this.waiting+' 项待同步' : '已开启'
    } catch (_) { this.cloudStatus = '暂不可用' }
    if (this.route !== 'settings') return
    try {
      const pref = preferences.getPreferencesSync(context,{name:'notice_permission'})
      const asked = pref?.getSync('asked',false) === true
      this.notifications = await notificationManager.isNotificationEnabled() ? '已开启' : asked ? '已关闭' : '未询问'
    } catch (_) { this.notifications = '暂不可用' }
  }
  private async scan():Promise<void> {
    if (this.scanning || this.cleaning || this.disposed) return
    this.scanning = true
    const context = getContext(this) as common.UIAbilityContext
    const values:number[] = []
    try {
      for (let i=0;i<cacheLabels.length;i++) {
        if (this.disposed) return
        try { values.push(await inspectCategory(context.cacheDir,i,false,() => this.disposed)) }
        catch (_) { values.push(-1) }
      }
      this.sizes = values
      if (this.route === 'storage') {
        try { this.downloads = await offlineBytes(context.filesDir) }
        catch (_) { this.downloads = -1 }
      }
    } finally { this.scanning = false }
  }
  private confirmClear():void {
    if (this.scanning || this.cleaning || !totalSize(this.sizes,this.selected)) return
    AlertDialog.show({
      title:'清理所选缓存？',message:'将移除本机所选的公共缓存。已下载线路、离线底图、活动记录、原图和待上传内容都会保留。',
      primaryButton:{value:'取消',action:() => {}},
      secondaryButton:{value:'清理 '+fileSize(totalSize(this.sizes,this.selected))+' 缓存',fontColor:'#E04039',action:() => this.clearSelected()}
    })
  }
  private async clearSelected():Promise<void> {
    if (this.scanning || this.cleaning || this.disposed) return
    const root = getContext(this).cacheDir
    this.cleaning = true
    this.cancelled = false
    this.completed = 0
    this.total = this.sizes.filter((size:number,i:number) => this.selected[i] && size >= 0).length
    this.cleared = ''
    let bytes = 0
    const failed:string[] = []
    try {
      for (let i=0;i<cacheLabels.length;i++) {
        if (this.cancelled) break
        if (!this.selected[i] || this.sizes[i] < 0) continue
        try { bytes += await inspectCategory(root,i,true,() => this.cancelled) }
        catch (_) { failed.push(cacheLabels[i]) }
        this.completed++
      }
      this.cleared = (this.cancelled ? '已停止，' : '')+'已移除 '+fileSize(bytes)+' 缓存数据'+
        (failed.length ? '。未清理：'+failed.join('、') : '')
    } finally { this.cleaning = false; this.scan() }
  }
  private async action(dest:string):Promise<void> {
    try {
      if (dest === 'osmPolicy' || dest === 'nasaPolicy') {
        const url = dest === 'osmPolicy' ? 'https://osmfoundation.org/wiki/Privacy_Policy' : 'https://www.nasa.gov/privacy/'
        await (getContext(this) as common.UIAbilityContext).openLink(url)
      } else if (dest === 'os') {
        await (getContext(this) as common.UIAbilityContext).startAbility({
          bundleName:'com.huawei.hmos.settings',abilityName:'com.huawei.hmos.settings.MainAbility',
          uri:'application_info_entry',parameters:{pushParams:(getContext(this) as common.UIAbilityContext).abilityInfo.bundleName}
        })
      } else if (dest === 'identity' && (!api.token || api.guest)) this.navigate('login','')
      else if (dest) this.navigate(dest,'')
    } catch (_) { this.hint = dest === 'os' ? '请打开系统设置，在应用管理中查找「在路上」。' : '操作未完成，请稍后重试' }
  }

  // Builder string arguments are snapshots. Resolve live values while rendering.
  private rowValue(dest:string, fallback:string):string {
    if (dest === 'storage') return this.scanning ? '计算中' : '缓存 '+fileSize(totalSize(this.sizes,this.selected))
    if (dest === 'offline') return this.scanning ? '计算中' : fileSize(this.downloads)
    if (this.route === 'settings') {
      if (dest === 'notification') return this.notifications
      if (dest === 'location') return this.locationLabel
      if (dest === 'cloud') return this.cloudStatus
    }
    return fallback
  }
  @Builder
  row(icon:string, name:string, dest:string, detail:string = '') {
    Row({space:12*this.unit}) {
      if (icon) {
        Stack() { LineIcon({name:icon,tint:ACCENT,side:icon==='about'?28:20}) }.width(25*this.unit)
      }
      Text(name).fontSize(17*this.unit).layoutWeight(1).fontColor(dest === 'os' ? ACCENT : '#151515')
      if (this.rowValue(dest,detail)) { Text(this.rowValue(dest,detail)).fontSize(15*this.unit).fontColor(MUTE).maxLines(1) }
      if (dest && dest !== 'os') {
        Stack() {
          Path().commands('M2 1L7 6L2 11').width('9px').height('12px')
            .scale({x:vp2px(this.unit),y:vp2px(this.unit)}).stroke('#C2C3C6')
            .strokeWidth('2px').strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).fill(Color.Transparent)
        }.width(9*this.unit).height(12*this.unit).accessibilityLevel('no')
      }
    }.constraintSize({minHeight:52.5*this.unit}).padding({left:20*this.unit,right:20*this.unit,top:8*this.unit,bottom:8*this.unit}).width('100%').id('settings-'+(dest || icon))
      .onClick(() => this.action(dest))
  }
  @Builder
  group(heading:string, content:string) {
    if (heading) {
      Text(heading).fontSize(16*this.unit).lineHeight(21*this.unit).fontWeight(FontWeight.Medium).fontColor('#868A8C')
        .margin({left:20*this.unit,top:(content==='account'||content==='clean'?18:28)*this.unit,bottom:10*this.unit})
    }
    Column() {
      if (content === 'account') { this.account() }
      else if (content === 'dataRows') { this.dataRows() }
      else if (content === 'notices') { this.notices() }
      else if (content === 'policies') { this.policies() }
      else if (content === 'permissions') { this.permissions() }
      else if (content === 'contacts') { this.contacts() }
      else if (content === 'sys') { this.sys() }
      else if (content === 'clean') { this.clean() }
      else if (content === 'localFiles') { this.localFiles() }
      else if (content === 'diagnostics') { this.diagnostics() }
    }.width('100%').backgroundColor(Color.White).borderRadius(26*this.unit).clip(true).margin({top:heading ? 0 : 42*this.unit})
  }
  @Builder
  dividerLine() {
    Row() { Divider().strokeWidth(0.65).color('#DADADD').layoutWeight(1) }
      .width('100%').padding({left:(this.route==='storage' ? 47 : 56)*this.unit,right:20*this.unit})
  }
  @Builder
  account() {
    this.row('identity','账号与安全','identity',api.method || '未登录')
    this.dividerLine()
    this.row('privacy','隐私设置','privacy')
  }
  @Builder
  dataRows() {
    this.row('location','定位权限','location')
    this.dividerLine()
    this.row('cloud','徒步云同步','cloud')
    this.dividerLine()
    this.row('storage','存储空间','storage')
  }
  @Builder
  notices() { this.row('notification','消息通知','notification') }
  @Builder
  policies() {
    this.row('terms','用户协议','terms')
    this.dividerLine()
    this.row('privacyPolicy','隐私政策','privacyPolicy')
    if (this.route !== 'about') {
      this.dividerLine()
      this.row('about','关于 在路上','about','1.6.3')
    }
  }
  @Builder
  permissions() {
    this.row('location','定位与隐私','location')
    this.dividerLine()
    this.row('notification','消息通知','notification')
  }
  @Builder
  contacts() {
    this.row('privacy','隐私与举报',api.token && !api.guest ? 'privacyChat' : 'login',api.token && !api.guest ? '' : '登录')
  }
  @Builder
  localFiles() {
    this.row('history','离线线路与底图','offline')
    this.dividerLine()
    this.row('cloud','待同步任务','',this.waiting+' 项')
  }
  @Builder
  clean() {
    ForEach(cacheLabels,(label:string,i:number) => {
      Row({space:10*this.unit}) {
        Text(this.selected[i] ? '✓' : '').width(17*this.unit).height(17*this.unit).lineHeight(17*this.unit).borderRadius(9).fontSize(13*this.unit)
          .fontColor(Color.White).fontWeight(FontWeight.Bold).textAlign(TextAlign.Center)
          .backgroundColor(this.selected[i] ? ACCENT : Color.Transparent)
          .border({width:1,color:this.selected[i] ? ACCENT : MUTE})
        Text(label).fontSize(17*this.unit).layoutWeight(1)
        Text(this.scanning ? '计算中' : fileSize(this.sizes[i])).fontSize(17*this.unit).fontColor(MUTE)
      }.height(73.5*this.unit).width('100%').padding({left:20*this.unit,right:20*this.unit}).enabled(!this.cleaning && !this.scanning && this.sizes[i]>=0)
        .accessibilityText(label + '，' + fileSize(this.sizes[i]) + (this.selected[i] ? '，已选择' : '，未选择'))
        .id('storage-category-'+i).onClick(() => { this.selected[i] = !this.selected[i] })
      this.dividerLine()
    })
    if (this.cleaning) {
      Progress({value:this.completed,total:this.total}).color(PINE).width('88%').margin(12)
      Text('停止清理').fontColor(PINE).padding(16).onClick(() => { this.cancelled = true })
    } else {
      Text('清理所选缓存  '+fileSize(totalSize(this.sizes,this.selected))).fontSize(17*this.unit).fontColor('#FF3B30')
        .width('100%').height(73.5*this.unit).padding({left:20*this.unit}).enabled(!this.scanning && totalSize(this.sizes,this.selected)>0)
        .id('storage-clear').onClick(() => this.confirmClear())
    }
    if (this.cleared) { Text(this.cleared).fontSize(13*this.unit).fontColor(MUTE).padding(14) }
  }
  @Builder
  diagnostics() {
    this.row('','缓存读取命中 / 未命中','',publicRegions.hits+' / '+publicRegions.misses)
    this.dividerLine()
    this.row('','网络传输','',String(publicRegions.transferred))
    this.dividerLine()
    this.row('','写入 / 拒绝写入','',publicRegions.writes+' / '+publicRegions.rejected)
  }
  @Builder
  sys() {
    this.row('location','定位权限','',this.locationLabel)
    this.dividerLine()
    this.row('','打开 在路上 的系统设置','os')
  }
  @Builder
  blurb(label:string,msg:string) {
    Text(label).fontColor(MUTE).fontSize(14*this.unit).lineHeight(19*this.unit).margin({top:28*this.unit,bottom:10*this.unit,left:20*this.unit})
    Text(msg).lineHeight(22*this.unit).fontSize(15*this.unit).padding({left:20*this.unit,right:20*this.unit,top:13*this.unit,bottom:13*this.unit})
      .backgroundColor(Color.White).borderRadius(26*this.unit).width('100%')
  }
  @Builder
  footer(msg:string) {
    Text(msg).fontColor(MUTE).fontSize(13*this.unit).lineHeight(17*this.unit).padding({top:8*this.unit,bottom:3*this.unit,left:20*this.unit,right:20*this.unit})
  }

  build() {
    Column() {
      NavTitle({title:titles[this.route] || '设置', back:() => this.navigate('back','')})
      Scroll() {
        Column() {
          if (this.route === 'settings') {
            this.group('账号与隐私','account')
            this.group('徒步与数据','dataRows')
            this.group('通知','notices')
            this.group('关于','policies')
            Stack() { LineIcon({name:'about',side:32}) }.opacity(0.3).margin({top:28}).alignSelf(ItemAlign.Center)
          } else if (this.route === 'privacy') {
            this.group('','permissions')
            this.group('联系权限','contacts')
          } else if (this.route === 'location') {
            this.group('','sys')
            this.blurb('什么时候会读取位置','定位获准后，打开记录地图时，本应用会用系统定位更新地图蓝点。轻点定位按钮可请求当前位置，跟随时地图会随你移动。开始或继续徒步后，本应用会持续取得位置并记录你走过的路线。活动进行中，即使收起地图、切换 App 或锁屏，记录仍可继续。暂停或结束会停止轨迹采样。')
            this.blurb('设备上保存了什么','位置坐标、采样时间和可用的海拔与精度用于绘制轨迹、计算路程和爬升。徒步记录默认保存在这台设备的 App 存储空间内。清理公共缓存不会移除轨迹和标记。')
            this.blurb('你主动选择备份时','登录并开启徒步云同步后，在该账号下开始并完成的活动会随轨迹、标记、正式评价和所选照片同步到当前账号。之前的本机活动可在详情中单独加入同步。文件存放在阿里云 OSS，只允许当前账号读取。已同步的活动可在其他设备登录同一账号后恢复。')
            this.blurb('沿途照片和标记','在记录中拍照或标记地点时，本应用将标记的位置、时间及你选择的照片保存在本机，并在活动地图上显示。打开相机时会使用系统相机权限。删除本机活动会同时移除这些标记和应用保存的照片副本。')
            this.blurb('地图与网络','浏览新区域或切换图层时，应用可能向 OpenStreetMap 或 NASA GIBS 请求对应区域的地图。搜索地点时，查询词和所选区域会提交给在路上服务。没有网络时，底图细节可能无法显示，只要系统仍能提供位置，活动就可以继续记录。')
            Column() {
              Row() {
                Text('地图来源').layoutWeight(1)
                Text(this.provider==='amap'?'高德地图':'原生地图').fontColor(PINE).fontSize(16*this.unit)
                Text('  ›').fontColor(MUTE).fontSize(20)
              }.height(52*this.unit).width('100%').id('settings.map.provider')
                .bindMenu([{value:'原生地图',action:()=>chooseMap(this.getUIContext(),false)},
                  {value:'高德地图',action:()=>chooseMap(this.getUIContext(),true)}])
              Divider().color('#19000000')
              Text('阅读高德地图隐私政策').height(52*this.unit).width('100%').fontColor(PINE).onClick(() => readMapPolicy())
              Divider().color('#19000000')
              Text('阅读 OpenStreetMap 隐私政策').height(52*this.unit).width('100%').fontColor(PINE).onClick(() => this.action('osmPolicy'))
              Divider().color('#19000000')
              Text('阅读 NASA 隐私政策').height(52*this.unit).width('100%').fontColor(PINE).onClick(() => this.action('nasaPolicy'))
            }.backgroundColor(Color.White).padding({left:20*this.unit,right:20*this.unit}).borderRadius(26*this.unit).margin({top:8})
            this.blurb('第三方地图服务',MAP_INFO)
            this.blurb('管理权限和记录','你可以在系统设置中更改「在路上」的定位授权或关闭精确位置。大致位置通常不足以描绘山路。撤回权限后，已保存的活动仍可管理。删除本机活动时，已有云端备份不受影响。')
            this.blurb('你主动共享位置时','共享位置可从现场或队伍中关闭。请在开启共享前核对参与者及共享范围。')
          } else if (this.route === 'storage') {
            this.group('可清理缓存','clean')
            this.footer('只统计本应用管理的可再下载内容。清理后，再次浏览可能消耗流量。实际可用空间由系统计算。')
            this.group('保留在本机','localFiles')
            this.footer('清理缓存不会删除徒步记录、原始照片、导入文件、待传任务或离线下载。离线包和底图请单独管理。')
            if (this.debugMode) { this.group('本次运行 · 诊断','diagnostics') }
          } else {
            Stack() { LineIcon({name:'about',side:54}) }.alignSelf(ItemAlign.Center).margin({top:28})
            Text('在路上').fontSize(23).fontWeight(FontWeight.Bold).alignSelf(ItemAlign.Center).padding(12)
            Text('1.6.3').fontColor(MUTE).alignSelf(ItemAlign.Center)
            this.group('','policies')
          }
          if (this.hint) { Text(this.hint).fontColor(PINE).padding(16) }
        }.padding({left:16*this.unit,right:16*this.unit,bottom:60}).width('100%').alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor(MIST)
      .onAreaChange((_old:Area,next:Area) => { this.unit = profileScale(Number(next.width)) })
  }
}
