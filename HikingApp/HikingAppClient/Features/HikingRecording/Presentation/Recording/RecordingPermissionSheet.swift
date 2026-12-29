import SwiftUI
import CoreLocation

struct RecordingPermissionSheet: View {
    @ObservedObject var session: HikingRecordingSession
    let lime: Color
    let ink: Color
    let close: () -> Void
    let start: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var settingsFailed = false

    private let green = Color(red: 0.08, green: 0.35, blue: 0.23)

    var body: some View {
        // Read both system settings again on foreground, even if location did not change.
        let state = session.recordingPermissions
        VStack(spacing: 12) {
            HStack {
                Text(L10n.ui("记录权限")).font(.title2.bold())
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.body.weight(.medium))
                        .frame(width: 34, height: 34).background(green.opacity(0.09), in: Circle())
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.ui("关闭"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    permission(L10n.ui("后台定位"), detail: locationDetail(state)) {
                        if state.canStart && state.precise {
                            check(L10n.ui("可用"))
                        } else if state.location == .restricted {
                            Text(L10n.ui("受限制")).font(.subheadline)
                        } else if state.location != .notDetermined {
                            settingsButton
                        }
                    }
                    if let enabled = state.liveActivities {
                        Divider()
                        permission(L10n.ui("锁屏实时活动"), detail: L10n.ui("锁屏时可查看记录状态、耗时、里程和爬升。关闭此功能也能记录轨迹。")) {
                            if enabled { check(L10n.ui("已开启")) }
                            else { settingsButton }
                        }
                    }
                    Text(L10n.ui("暂停或结束记录后，停止为本次轨迹采集位置。"))
                        .font(.footnote).foregroundStyle(.secondary)
                    if settingsFailed {
                        Text(L10n.ui("无法打开设置，请在系统设置中查看本应用的权限。")).font(.footnote)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollBounceBehavior(.basedOnSize)
            Button {
                if state.canStart { start() }
                else if state.location == .notDetermined { session.requestMapLocation() }
                else if state.location == .restricted { close() }
                else { openSettings() }
            } label: {
                Text(primaryTitle(state)).font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .background(lime, in: Capsule())
            }
            .disabled(scene != .active)
            .accessibilityIdentifier("recording.permissions.primary")
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 22).padding(.vertical, 16)
        .background(LinearGradient(colors: [lime.opacity(0.13), .white, .white], startPoint: .top, endPoint: .bottom))
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(440), .large])
    }

    private func permission<Status: View>(_ title: String, detail: String, @ViewBuilder status: () -> Status) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text(title).font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                status()
            }
            Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func check(_ text: String) -> some View {
        Label(text, systemImage: "checkmark").font(.subheadline.bold()).foregroundStyle(green)
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            HStack {
                Text(L10n.ui("去设置"))
                Image(systemName: "arrow.right")
            }.font(.subheadline.bold()).foregroundStyle(green)
                .padding(.horizontal, 14).frame(minHeight: 36).background(green.opacity(0.09), in: Capsule())
                .frame(minHeight: 44)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url) { accepted in settingsFailed = !accepted }
    }

    private func primaryTitle(_ state: RecordingPermissions) -> String {
        if state.canStart { return L10n.ui("开始记录") }
        if state.location == .restricted { return L10n.ui("知道了") }
        return state.location == .notDetermined ? L10n.ui("允许定位") : L10n.ui("前往定位设置")
    }

    private func locationDetail(_ state: RecordingPermissions) -> String {
        switch state.location {
        case .notDetermined:
            L10n.ui("请允许使用 App 期间定位，以便在锁屏或切换应用后继续记录轨迹。")
        case .restricted:
            L10n.ui("设备限制了定位访问，解除限制后才能记录轨迹。")
        case .authorizedAlways, .authorizedWhenInUse:
            state.precise
                ? L10n.ui("开始记录后，锁屏或切换应用也能继续记录轨迹。强制退出应用会中断记录。")
                : L10n.ui("当前仅允许大致位置。建议开启精确位置，否则轨迹可能不完整，偏航判断也会暂停。")
        default:
            L10n.ui("请在系统设置中选择「使用 App 期间」，并建议开启「精确位置」。若系统定位服务已关闭，请先开启。")
        }
    }
}
