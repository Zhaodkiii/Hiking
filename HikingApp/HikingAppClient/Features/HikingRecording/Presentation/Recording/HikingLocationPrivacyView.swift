import SwiftUI
import UIKit

struct HikingLocationPrivacyView: View {
    @Environment(\.openURL) private var openURL

    @Environment(\.scenePhase) private var phase
    @State private var access = LocationAccess.title

    var body: some View {
        List {
            Section {
                SettingRow(icon: "location", title: L10n.ui("定位权限"), detail: access)
                Button(L10n.ui("打开 Hiking 的系统设置", L10n.appName)) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Group {
                Section(L10n.ui("什么时候会读取位置")) {
                    Text(L10n.ui("定位获准后，打开记录地图时，Hiking 会用系统定位更新地图蓝点。轻点定位按钮可请求当前位置，跟随时地图会随你移动。开始或继续徒步后，Hiking 会持续取得位置并记录你走过的路线。活动进行中，即使收起地图、切换 App 或锁屏，记录仍可继续。暂停或结束会停止轨迹采样。"))
                }
                Section(L10n.ui("中断后自动续记")) {
                    Text(L10n.ui("开启自动续记并授权「始终允许」后，仅在记录期间监听显著位置变化。若系统中断记录，应用可能在两小时内被唤醒并从新轨迹段继续。暂停或结束后停止监听。"))
                }
                Section(L10n.ui("设备上保存了什么")) {
                    Text(L10n.ui("位置坐标、采样时间和可用的海拔与精度用于绘制轨迹、计算路程和爬升。徒步记录默认保存在这台设备的 App 存储空间内，轨迹目录已排除系统备份。"))
                }
                Section(L10n.ui("你主动选择备份时")) {
                    Text(L10n.ui("登录并开启徒步云同步后，在该账号下开始并完成的活动会随轨迹、标记、正式评价和所选照片同步到当前账号。之前的本机活动可在详情单独加入同步。文件存放在阿里云 OSS，只允许当前账号读取。已同步的活动可在其他设备登录同一账号后恢复。"))
                }
                Section(L10n.ui("沿途照片和标记")) {
                    Text(L10n.ui("在记录中拍照或标记地点时，Hiking 将标记的位置、时间及你选择的照片保存在本机，并在活动地图上显示。打开相机时会使用系统相机权限。删除活动会同时移除这些标记和应用保存的照片副本。"))
                }
                Section(L10n.ui("地图与网络")) {
                    Text(L10n.ui("底图由 Apple 地图提供。浏览新区域或切换图层时，系统可能联网加载底图和缩略图。主动搜索地点时，系统会将查询词及可用的附近区域提交给 Apple 地图。没有网络时，底图细节可能无法显示，只要系统仍能提供位置，活动就可以继续记录。"))
                    if let url = URL(string: "https://www.apple.com.cn/legal/privacy/data/zh-cn/apple-maps/") {
                        Link(L10n.ui("阅读 Apple 地图与隐私"), destination: url)
                    }
                }
                Section(L10n.ui("管理权限和记录")) {
                    Text(L10n.ui("你可以在系统设置中更改 Hiking 的定位授权或关闭精确位置。大致位置通常不足以描绘山路。撤回权限后，已保存的活动仍可管理。开启同步时，在活动详情删除已绑定当前账号的活动也会同步到其他设备。"))
                }
            }.font(.subheadline).lineSpacing(4)
        }
        .onChange(of: phase, initial: true) { if phase == .active { access = LocationAccess.title } }
        .navigationTitle(L10n.ui("定位与隐私"))
        .settingsSurface()
    }
}
