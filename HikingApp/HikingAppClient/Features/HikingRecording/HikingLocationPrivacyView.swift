import SwiftUI
import UIKit

struct HikingLocationPrivacyView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section("什么时候会读取位置") {
                Text("轻点地图回中会请求一次当前位置。开始或继续徒步后，Hiking 会持续取得位置并记录你走过的路线。活动进行中，即使收起地图、切换 App 或锁屏，记录仍可继续。暂停或结束会停止轨迹采样。")
            }
            Section("设备上保存了什么") {
                Text("位置坐标、采样时间和可用的海拔与精度用于绘制轨迹、计算路程和爬升。徒步记录保存在这台设备的 App 存储空间内，轨迹目录已排除系统备份。Hiking 的记录功能不会向业务服务器上传这些轨迹。")
            }
            Section("地图与网络") {
                Text("底图由 Apple 地图提供。浏览新区域或切换地图样式时，系统可能通过网络加载地图内容。没有网络时，底图细节可能无法显示，只要系统仍能提供位置，活动就可以继续记录。")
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
