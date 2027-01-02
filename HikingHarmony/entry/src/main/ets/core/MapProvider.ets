import { bundleManager, common } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { util } from '@kit.ArkTS'
import { promptAction, UIContext } from '@kit.ArkUI'

const PROVIDER = 'hiking.map.provider'
const CONSENT = 'amap-v1'
export const MAP_POLICY = 'https://lbs.amap.com/pages/privacy/'
export const MAP_INFO = '高德地图 SDK（HarmonyOS NEXT）由北京高德图强科技有限公司提供，用于显示底图、卫星影像和地图标注。启用后，SDK 可能在本机收集经纬度、GNSS、方向传感器、应用名称与版本、设备型号、系统信息及屏幕分辨率等信息，并通过网络请求地图。地点搜索仍由在路上服务处理。切回原生地图可撤回本项同意。'

interface Config {
  appId:string
  key:string
}
let key = ''
let issue = '当前版本未配置高德地图'
let store:preferences.Preferences|undefined
let owner:common.UIAbilityContext|undefined
export function amapKey():string { return key }

export function loadMapProvider(context:common.UIAbilityContext):void {
  owner = context
  key = ''
  store = undefined
  let selected = 'native'
  try {
    store = preferences.getPreferencesSync(context,{name:'hiking_maps'})
    const bytes = context.resourceManager.getRawFileContentSync('hiking-map-local.json')
    const cfg = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes)) as Config
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_SIGNATURE_INFO)
    if (cfg.appId && cfg.appId === info.signatureInfo.appId && /^[a-fA-F0-9]{32}$/.test(cfg.key)) {
      key = cfg.key
      if (store.getSync('selected','') === CONSENT) selected = 'amap'
    } else {
      issue = '当前安装包的签名与高德地图配置不匹配'
    }
  } catch (_) { issue = '当前版本未配置高德地图' }
  AppStorage.setOrCreate(PROVIDER,selected)
}

// Keep SDK initialization out of settings. A previously mounted map can
// supply its revoke action even after the user has left the map screen.
let onRevoke:(()=>void)|undefined
export function registerMapRevoke(action:()=>void):void { onRevoke=action }

function save(amap:boolean):void {
  AppStorage.setOrCreate(PROVIDER, amap ? 'amap' : 'native')
  if (!amap && onRevoke) {
    onRevoke()
    onRevoke=undefined
  }
  try {
    if (!store) return
    store.putSync('selected',amap ? CONSENT : 'native')
    store.flush().catch(()=>{promptAction.showToast({message:'地图选择未能保存至本机'})})
  } catch (_) { promptAction.showToast({message:'地图选择仅本次生效'}) }
}

export function mapUnavailable(message:string):void {
  if (AppStorage.get<string>(PROVIDER) !== 'amap') return
  save(false)
  promptAction.showToast({message:message+'，已切换至原生地图',duration:3200})
}

export function readMapPolicy():void {
  owner?.openLink(MAP_POLICY).catch(()=>{ promptAction.showToast({message:MAP_POLICY,duration:3500}) })
}

export function chooseMap(ui:UIContext,amap:boolean):void {
  if (!amap) { save(false);return }
  if (AppStorage.get<string>(PROVIDER)==='amap') return
  if (!key) {
    ui.getPromptAction().showToast({message:issue})
    return
  }
  ui.showAlertDialog({
    title:'使用高德地图？',message:MAP_INFO+'\n\n本操作不会开启位置共享，也不会修改徒步记录。',
    buttons:[
      {value:'阅读高德隐私政策',action:()=>readMapPolicy()},
      {value:'保留原生地图',action:()=>{}},
      {value:'同意并切换',fontColor:'#00634D',action:()=>save(true)}
    ]
  })
}
