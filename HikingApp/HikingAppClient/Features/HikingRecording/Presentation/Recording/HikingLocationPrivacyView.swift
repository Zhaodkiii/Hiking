import SwiftUI
import UIKit

struct HikingLocationPrivacyView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section("什么时候会读取位置") {
                Text("定位获准后，打开记录地图时，Apple 地图可以更新蓝点。轻点定位按钮可请求当前位置，跟随时地图会随你移动。开始或继续徒步后，Hiking 会持续取得位置并记录你走过的路线。活动进行中，即使收起地图、切换 App 或锁屏，记录仍可继续。暂停或结束会停止轨迹采样。")
            }
            Section("设备上保存了什么") {
                Text("位置坐标、采样时间和可用的海拔与精度用于绘制轨迹、计算路程和爬升。徒步记录默认保存在这台设备的 App 存储空间内，轨迹目录已排除系统备份。")
            }
            Section("你主动选择备份时") {
                Text("登录后，你可以在活动详情选择备份活动文件。确认后，Hiking 会把这次活动的轨迹和所列照片传到阿里云 OSS，当前账号可以下载这些文件。备份为私密文件，发布线路需要单独操作。删除本机活动会移除本机记录及照片副本，云端文件仍能用原账号访问。")
            }
            Section("沿途照片和标记") {
                Text("在记录中拍照或标记地点时，Hiking 将标记的位置、时间及你选择的照片保存在本机，并在活动地图上显示。打开相机时会使用系统相机权限。删除活动会同时移除这些标记和应用保存的照片副本。")
            }
            Section("地图与网络") {
                Text("底图由 Apple 地图提供。浏览新区域或切换图层时，系统可能联网加载底图和缩略图。主动搜索地点时，系统会将查询词及可用的附近区域提交给 Apple 地图。没有网络时，底图细节可能无法显示，只要系统仍能提供位置，活动就可以继续记录。")
                if let url = URL(string: "https://www.apple.com.cn/legal/privacy/data/zh-cn/apple-maps/") {
                    Link("阅读 Apple 地图与隐私", destination: url)
                }
            }
            Section("管理权限和记录") {
                Text("你可以在系统设置中更改 Hiking 的定位授权或关闭精确位置。大致位置通常不足以描绘山路。撤回权限不会删除已经保存的活动，可在本地记录列表中单独删除。")
                Button("打开 Hiking 的系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        }
        .navigationTitle("定位与隐私")
    }
}
