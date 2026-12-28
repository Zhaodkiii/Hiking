import CoreLocation
import SwiftUI
import WebKit

enum SettingsTheme {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.42, green: 0.85, blue: 0.64, alpha: 1)
            : UIColor(red: 0.025, green: 0.39, blue: 0.23, alpha: 1)
    })
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemGroupedBackground :
            UIColor(red: 0.94, green: 0.96, blue: 0.95, alpha: 1)
    })
}

extension View {
    func settingsSurface() -> some View {
        self.navigationBarTitleDisplayMode(.inline)
            .tint(SettingsTheme.accent)
            .environment(\.defaultMinListRowHeight, 52)
            .listSectionSpacing(18)
            .scrollContentBackground(.hidden)
            .background(SettingsTheme.canvas.ignoresSafeArea())
    }
}

struct SettingRow: View {
    let icon: String
    let title: String
    var detail = ""
    var arrow = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(icon == "applelogo" ? Color.primary : SettingsTheme.accent)
                .frame(width: 25)
                .accessibilityHidden(true)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                Text(title).foregroundStyle(.primary).layoutPriority(1)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            if arrow {
                Image(systemName: "chevron.forward").font(.footnote.bold())
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }
}

enum LocationAccess {
    static var title: String {
        switch CLLocationManager().authorizationStatus {
        case .authorizedAlways: L10n.ui("始终允许")
        case .authorizedWhenInUse: L10n.ui("使用期间")
        case .notDetermined: L10n.ui("未询问")
        case .restricted: L10n.ui("受限")
        case .denied: L10n.ui("已关闭")
        @unknown default: L10n.ui("未知")
        }
    }
}

struct SettingsView: View {
    @Environment(\.hikingActivityCloudSync) private var cloudSync
    @Environment(\.scenePhase) private var phase
    @State private var location = LocationAccess.title
    @State private var permission = "unknown"
    let session: UserSession?
    let api: DestinationAPI
    let pendingCount: Int
    let onAccountEntryTap: () -> Void
    let retryManagementPermissions: (() -> Void)?

    var body: some View {
        List {
            Section(L10n.ui("账号与隐私")) {
                Button(action: onAccountEntryTap) {
                    SettingRow(icon: "checkmark.shield", title: L10n.ui("账号与安全"),
                               detail: accountTitle, arrow: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.account")
                .accessibilityHint(signedIn ? L10n.ui("账号与安全") : L10n.text("settings.account.device_not_linked.accessibility_hint"))
                NavigationLink {
                    PrivacyOptions(signedIn: signedIn, signIn: onAccountEntryTap)
                } label: {
                    SettingRow(icon: "hand.raised", title: L10n.ui("隐私设置"))
                }.accessibilityIdentifier("settings.privacy")
                if let retryManagementPermissions {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.ui("地点管理权限加载失败"))
                        Button(L10n.ui("重新检查权限"), action: retryManagementPermissions)
                            .buttonStyle(.borderless)
                    }
                }
            }
            Section(L10n.ui("徒步与数据")) {
                NavigationLink { HikingLocationPrivacyView() } label: {
                    SettingRow(icon: "location", title: L10n.ui("定位权限"), detail: location)
                }.accessibilityIdentifier("settings.location")
                if let cloudSync { CloudSettingsLink(cloud: cloudSync) }
                NavigationLink {
                    HikingStorageView(api: api, pendingCount: pendingCount)
                } label: {
                    SettingRow(icon: "internaldrive", title: L10n.ui("存储空间"), detail: storage)
                }.accessibilityIdentifier("settings.storage")
            }
            Section(L10n.ui("通知")) {
                NavigationLink { NoticeSettingsView(signIn: onAccountEntryTap) } label: {
                    SettingRow(icon: "bell", title: L10n.ui("消息通知"),
                               detail: NoticeSettingsView.permissionTitle(permission))
                }.accessibilityIdentifier("notice.settings")
            }
            Section(L10n.ui("关于")) {
                LegalLinks()
                NavigationLink { HikingAboutView() } label: {
                    SettingRow(icon: "mountain.2", title: L10n.ui("关于 Hiking", L10n.appName), detail: HikingAboutView.version)
                }.accessibilityIdentifier("settings.about")
            }
            Image(systemName: "mountain.2").font(.title2)
                .foregroundStyle(SettingsTheme.accent.opacity(0.35))
                .frame(maxWidth: .infinity).listRowBackground(Color.clear).accessibilityHidden(true)
        }
        .navigationTitle(L10n.text("settings.title", fallback: "设置"))
        .settingsSurface()
        .task(id: phase) {
            guard phase == .active else { return }
            location = LocationAccess.title
            permission = await NoticePermissions.live.read().0
            await HikingStorageManager.shared.scan()
        }
    }

    private var storage: String {
        let model = HikingStorageManager.shared
        guard model.sizes.count == HikingCacheCategory.allCases.count else {
            return model.scanning ? L10n.ui("计算中") : L10n.ui("暂不可用")
        }
        return L10n.ui("缓存 {1}", model.sizes.values.reduce(0, +).formatted(.byteCount(style: .file)))
    }

    private var signedIn: Bool { session?.isDeviceAccount == false }
    private var accountTitle: String {
        guard signedIn, let session else { return L10n.text("settings.account.device_not_linked") }
        let key = "account_management.sign_in." + session.signInMethod.rawValue
        return L10n.text(key)
    }
}

private struct CloudSettingsLink: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    private var status: String {
        if cloud.accountID == nil { return L10n.text("settings.account.device_not_linked") }
        if !cloud.isEnabled { return L10n.ui("已关闭") }
        if cloud.isWorking { return L10n.ui("同步中") }
        if !cloud.restoreFailures.isEmpty { return L10n.ui("需要重新恢复的活动") }
        if cloud.pendingCount > 0 { return L10n.ui("{1} 项待同步", String(cloud.pendingCount)) }
        return L10n.ui("已开启")
    }
    var body: some View {
        NavigationLink { HikingCloudSyncSettings(cloud: cloud) } label: {
            SettingRow(icon: "icloud", title: L10n.ui("徒步云同步"), detail: status)
        }.accessibilityIdentifier("hiking.sync.settings")
    }
}

private struct PrivacyOptions: View {
    let signedIn: Bool
    let signIn: () -> Void
    var body: some View {
        List {
            Section {
                NavigationLink { HikingLocationPrivacyView() } label: {
                    SettingRow(icon: "location", title: L10n.ui("定位与隐私"))
                }
                NavigationLink { NoticeSettingsView(signIn: signIn) } label: {
                    SettingRow(icon: "bell", title: L10n.ui("消息通知"))
                }
            }
            Section(L10n.ui("联系权限")) {
                if signedIn {
                    NavigationLink { ChatPrivacySettings() } label: {
                        SettingRow(icon: "hand.raised", title: L10n.ui("隐私与举报"))
                    }
                } else {
                    Button(action: signIn) {
                        SettingRow(icon: "hand.raised", title: L10n.ui("隐私与举报"), detail: L10n.ui("登录"), arrow: true)
                    }.buttonStyle(.plain)
                }
            }
        }.navigationTitle(L10n.ui("隐私设置")).settingsSurface()
    }
}

private struct HikingAboutView: View {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    var body: some View {
        List {
            VStack(spacing: 10) {
                Image(systemName: "mountain.2").font(.largeTitle).foregroundStyle(SettingsTheme.accent)
                Text(verbatim: L10n.appName).font(.title2.bold())
                Text(verbatim: Self.version).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).padding(.vertical, 28).listRowBackground(Color.clear)
            LegalLinks()
        }.navigationTitle(L10n.ui("关于 Hiking", L10n.appName)).settingsSurface()
    }
}

private struct LegalLinks: View {
    var body: some View {
        link("用户协议", "doc.text", AppEnvironment.current.termsOfServiceURL)
        link("隐私政策", "lock", AppEnvironment.current.privacyPolicyURL)
    }

    private func link(_ key: String, _ icon: String, _ url: URL) -> some View {
        NavigationLink {
            LegalPage(url: url).navigationTitle(L10n.ui(key))
        } label: {
            SettingRow(icon: icon, title: L10n.ui(key))
        }
    }
}

private struct LegalPage: View {
    let url: URL
    @State private var failed = false
    @State private var loading = true

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView {
                    Label(L10n.ui("暂时无法加载网页"), systemImage: "doc.text")
                } description: {
                    Text(url.host() ?? url.absoluteString)
                } actions: {
                    Button(L10n.ui("重试")) {
                        loading = true
                        failed = false
                    }.buttonStyle(.borderedProminent)
                    Link(L10n.ui("在浏览器中打开"), destination: url)
                }
            } else {
                LegalWebView(url: url, failed: $failed, loading: $loading)
                    .overlay { if loading { ProgressView() } }
            }
        }
        .settingsSurface()
    }
}

private struct LegalWebView: UIViewRepresentable {
    let url: URL
    @Binding var failed: Bool
    @Binding var loading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(view: self) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url, timeoutInterval: 15))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let view: LegalWebView
        init(view: LegalWebView) { self.view = view }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
                view.failed = true
                return .cancel
            }
            return .allow
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            view.loading = false
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { view.failed = true }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { view.failed = true }
        }
    }
}
