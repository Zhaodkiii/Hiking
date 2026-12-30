import SwiftUI
import CoreLocation

struct RecordingPermissionSheet: View {
    @ObservedObject var session: HikingRecordingSession
    let ink: Color
    let close: () -> Void
    let start: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var settingsFailed = false

    var body: some View {
        let state = session.recordingPermissions
        let hasBackground = state.location == .authorizedAlways
        let height: CGFloat = 492 + (state.liveActivities == nil ? 0 : 76)
            + (state.canStart && session.supportsRecovery ? 94 : 0)
        VStack(spacing: 0) {
            HStack {
                Image(systemName: hasBackground ? "checkmark" : "location.slash.fill")
                    .font(.title2.bold()).foregroundStyle(Color.trailPrimary)
                    .frame(width: 48, height: 48).background(Color.trailWash, in: Circle())
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.subheadline.bold())
                        .frame(width: 32, height: 32).background(ink.opacity(0.06), in: Circle())
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.ui("关闭"))
            }.padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(hasBackground ? L10n.ui("后台定位已开启") : L10n.ui("后台定位权限"))
                        .font(.title.bold())
                    Text(hasBackground
                         ? L10n.ui("定位权限已设为「始终允许」。锁屏或切换应用后，也能继续记录徒步轨迹。")
                         : L10n.ui("请将定位权限设为「始终允许」后再记录。"))
                        .font(.body).foregroundStyle(.secondary).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    RecordingMotionPermission(openSettings: openSettings, access: session.motionAccess)
                    if state.canStart && session.supportsRecovery {
                        Divider()
                        Toggle(isOn: Binding(get: { session.autoResumeEnabled }, set: session.setAutoResume)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.ui("中断后自动续记")).font(.headline)
                                Text(L10n.ui("若系统终止应用，位置显著变化时可尝试恢复记录。"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.tint(Color.trailPrimary)
                        if session.autoResumeEnabled && UIApplication.shared.backgroundRefreshStatus != .available {
                            note(L10n.ui("后台 App 刷新受限，系统可能无法唤醒应用。请检查系统设置和低电量模式。"))
                        }
                    }
                    if let enabled = state.liveActivities {
                        Divider().padding(.top, 4)
                        HStack(spacing: 12) {
                            Image(systemName: "iphone").font(.title3).foregroundStyle(Color.trailPrimary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.ui("锁屏实时活动")).font(.headline)
                                Text(L10n.ui("锁屏查看耗时和里程，可选。")).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if enabled {
                                Label(L10n.ui("已开启"), systemImage: "checkmark")
                                    .font(.footnote.bold()).foregroundStyle(Color.trailPrimary)
                            } else {
                                Button(L10n.ui("去设置"), action: openSettings)
                                    .font(.subheadline.bold()).foregroundStyle(Color.trailPrimary).frame(minHeight: 44)
                            }
                        }
                    }
                    if !state.precise && state.canStart {
                        Button(L10n.ui("当前仅允许大致位置。建议开启精确位置，否则轨迹可能不完整，偏航判断也会暂停。"), action: openSettings)
                            .font(.footnote).foregroundStyle(Color.trailPrimary).multilineTextAlignment(.leading)
                    }
                    if settingsFailed { note(L10n.ui("无法打开设置，请在系统设置中查看本应用的权限。")) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollBounceBehavior(.basedOnSize)
            Button(action: start) {
                Text(L10n.ui("开始记录")).font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.white).background(Color.trailPrimary, in: Capsule())
            }
            .disabled(scene != .active)
            .accessibilityIdentifier("recording.permissions.primary")
            .padding(.vertical, 14)
            note(L10n.ui("仅在记录时采集轨迹，暂停或结束后停止。强制退出可能中断记录。"))
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
        .presentationBackground(.white)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(height), .large])
        .preferredColorScheme(.light)
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url) { accepted in settingsFailed = !accepted }
    }
}

/// Exists only while an explicit recording or permission action is pending.
struct RecordingLocationAccessSheet: View {
    @ObservedObject var session: HikingRecordingSession
    let ink: Color
    let close: () -> Void
    let granted: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scene
    @State private var finished = false
    @State private var settingsFailed = false

    var body: some View {
        let step = session.recordingPermissions.step
        ZStack {
            Color.clear.ignoresSafeArea()
            switch step {
            case .basic:
                purpose
                    .frame(maxHeight: .infinity, alignment: .top)
                    .task(id: scene) {
                        guard scene == .active, !finished else { return }
                        // Let the explanation appear behind the native authorization alert.
                        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                        if session.recordingPermissions.step == .basic { session.requestMapLocation() }
                    }
            case .denied, .restricted:
                Color.black.opacity(0.32).ignoresSafeArea()
                ViewThatFits(in: .vertical) {
                    denied(restricted: step == .restricted)
                    ScrollView { denied(restricted: step == .restricted) }
                }.padding(.horizontal, 32)
            case .background, .ready: EmptyView()
            }
        }
        .foregroundStyle(ink)
        .presentationBackground(.clear)
        .preferredColorScheme(.light)
        // Present above the map and drawer without resizing either presenter.
        .sheet(isPresented: $showBackground, onDismiss: {
            if session.recordingPermissions.step == .background { cancel() }
            else { completeIfReady() }
        }) {
            ScrollView {
                backgroundContent
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: {
                        if $0 > 0 { contentHeight = $0 }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .presentationDetents([.height(contentHeight)])
            .presentationBackground(.white)
            .preferredColorScheme(.light)
            .foregroundStyle(ink)
        }
        .onChange(of: step, initial: true) { syncPresentation() }
        .onChange(of: scene) { syncPresentation() }
    }

    @State private var showBackground = false

    private func syncPresentation() {
        guard !finished, scene == .active else { return }
        // Finish the pending action directly. SwiftUI can coalesce a rapid
        // grant with presentation, in which case onDismiss never runs.
        if session.recordingPermissions.canStart {
            completeIfReady()
        } else {
            showBackground = session.recordingPermissions.step == .background
        }
    }

    private var purpose: some View {
        HStack(spacing: 12) {
            Image(systemName: "location.fill").font(.title3).foregroundStyle(Color.trailPrimary)
                .frame(width: 40, height: 40).background(Color.trailWash, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.ui("位置信息使用说明")).font(.subheadline.bold())
                Text(L10n.ui("用你的位置在地图上标出起点，并记录沿途轨迹。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(maxWidth: 480).background(.white, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 16).padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    private func denied(restricted: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "location.slash.fill")
                .font(.system(size: 25, weight: .medium)).foregroundStyle(Color.trailPrimary)
                .frame(width: 56, height: 56).background(Color.trailWash, in: Circle())
                .accessibilityHidden(true)
            Text(L10n.ui("定位权限未开启")).font(.title3.bold())
            Text(restricted ? L10n.ui("设备限制了定位访问，解除限制后才能记录轨迹。")
                            : L10n.ui("请到系统设置中打开「位置」，允许「在路上」访问你的位置。"))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            settingsError
            HStack(spacing: 12) {
                Button(restricted ? L10n.ui("知道了") : L10n.ui("取消"), action: cancel)
                    .frame(maxWidth: .infinity, minHeight: 46).background(ink.opacity(0.06), in: Capsule())
                if !restricted {
                    Button(L10n.ui("去设置"), action: openSettings)
                        .frame(maxWidth: .infinity, minHeight: 46).foregroundStyle(.white).background(Color.trailPrimary, in: Capsule())
                }
            }.font(.headline).padding(.top, 6)
        }
        .padding(22)
        .frame(maxWidth: 350)
        .background(.white, in: RoundedRectangle(cornerRadius: 28))
    }

    @State private var contentHeight: CGFloat = 540

    private var backgroundContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Basic access is resolved before this sheet appears.
            RecordingPermissionSection(
                title: L10n.ui("位置权限"),
                explanation: Text(L10n.ui("用于在地图上显示当前位置，并记录沿途轨迹。")),
                state: .granted
            )
            Divider().padding(.vertical, 4)
            RecordingPermissionSection(
                title: L10n.ui("后台定位权限"),
                explanation: explanation,
                state: session.recordingPermissions.location == .authorizedAlways
                    ? .granted : .action(L10n.ui("快速设置"), {
                        if session.needsAlwaysSettings { openSettings() }
                        else { session.requestRecordingAuthorization() }
                    }),
                identifier: "recording.permissions.primary"
            )
            Divider().padding(.vertical, 4)
            RecordingMotionPermission(openSettings: openSettings, access: session.motionAccess)
            settingsError
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 26)
        .padding(.vertical, 24)
    }

    private var explanation: Text {
        var text = AttributedString(session.needsAlwaysSettings
            ? L10n.ui("请在系统设置的「位置」中选择「始终允许」，再返回继续。")
            : L10n.ui("请选择「始终允许」，锁屏或切换应用时也能记录徒步轨迹。"))
        if let range = text.range(of: L10n.ui("始终允许")) {
            text[range].foregroundColor = .trailPrimary
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(text)
    }

    @ViewBuilder private var settingsError: some View {
        if settingsFailed {
            Text(L10n.ui("无法打开设置，请在系统设置中查看本应用的权限。")).font(.footnote)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url) { settingsFailed = !$0 }
    }

    private func cancel() {
        finished = true
        close()
    }

    private func completeIfReady() {
        guard !finished, scene == .active, session.recordingPermissions.canStart else { return }
        finished = true
        granted()
    }
}

private struct RecordingPermissionSection: View {
    enum State {
        case granted, unavailable
        case action(String, () -> Void)
    }

    let title: String
    let explanation: Text
    let state: State
    var identifier = "recording.permissions.location"
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            explanation.font(.subheadline).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Group {
                switch state {
                case .granted:
                    Label(L10n.ui("已授权"), systemImage: "checkmark")
                        .foregroundStyle(Color.trailPrimary)
                        .padding(.horizontal, 20).frame(minWidth: 108, minHeight: 44)
                        .background(Color.trailWash, in: Capsule())
                case .action(let label, let action):
                    Button(action: action) {
                        Text(label).foregroundStyle(.white)
                            .padding(.horizontal, 20).frame(minWidth: 108, minHeight: 44)
                            .background(Color.trailPrimary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(scene != .active)
                case .unavailable:
                    Text(L10n.ui("不可用")).foregroundStyle(.secondary)
                        .frame(minWidth: 108, minHeight: 44)
                        .background(Color.secondary.opacity(0.09), in: Capsule())
                }
            }
            .font(.subheadline.bold())
            .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecordingMotionPermission: View {
    let openSettings: () -> Void
    @ObservedObject var access: RecordingMotionAccess
    @Environment(\.scenePhase) private var scene

    private var state: RecordingPermissionSection.State {
        switch access.status {
        case .requestable: .action(L10n.ui("去授权"), access.request)
        case .denied: .action(L10n.ui("去设置"), openSettings)
        case .allowed: .granted
        case .unavailable: .unavailable
        }
    }

    var body: some View {
        RecordingPermissionSection(
            title: L10n.ui("运动与健身"),
            explanation: Text(access.status == .unavailable
                ? L10n.ui("当前设备不支持运动传感器，可继续使用 GPS 记录轨迹。")
                : L10n.ui("录制期间使用步数和气压计测得的相对高度，减少定位漂移并估算爬升。开启「运动与健身」后才能记录。")),
            state: state,
            identifier: "recording.permissions.motion"
        )
        .onChange(of: scene) { if scene == .active { access.refresh() } }
        .onDisappear { access.stop() }
    }
}
