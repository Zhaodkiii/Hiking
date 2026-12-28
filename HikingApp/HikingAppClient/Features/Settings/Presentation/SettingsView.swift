import SwiftUI

struct SettingsView: View {
    @Environment(\.hikingActivityCloudSync) private var cloudSync
    let session: UserSession?
    let api: DestinationAPI
    let pendingCount: Int
    let onAccountEntryTap: () -> Void
    let retryManagementPermissions: (() -> Void)?

    var body: some View {
        List {
            Section(L10n.text("settings.section.account", fallback: "账户")) {
                Button(action: onAccountEntryTap) {
                    HStack {
                        if let session, !session.isDeviceAccount {
                            AccountAvatarEntry(owner: session.accountID, compact: true)
                        } else { Image(systemName: "person.crop.circle") }
                        Text(L10n.text("settings.account_management", fallback: "账户管理"))
                        Spacer()
                        Text(accountTrailingText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .accessibilityHint(
                    session?.isDeviceAccount == true
                        ? L10n.text(
                            "settings.account.device_not_linked.accessibility_hint",
                            fallback: "打开登录页，将游客账户升级为正式账户"
                        )
                        : L10n.text("settings.account_management", fallback: "账户管理")
                )
                NavigationLink { NoticeSettingsView(signIn:onAccountEntryTap) } label: {
                    Label(L10n.ui("消息通知"),systemImage:"bell.badge")
                }.accessibilityIdentifier("notice.settings")
                NavigationLink {
                    HikingStorageView(api: api, pendingCount: pendingCount)
                } label: {
                    Label(L10n.ui("存储空间"), systemImage: "internaldrive")
                }
                .accessibilityIdentifier("settings.storage")
                if let retryManagementPermissions {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.ui("地点管理权限加载失败"))
                        Button(L10n.ui("重新检查权限"), action: retryManagementPermissions)
                            .buttonStyle(.borderless)
                    }
                }
            }
            Section(L10n.ui("徒步记录")) {
                if let cloudSync {
                    NavigationLink {
                        HikingCloudSyncSettings(cloud: cloudSync)
                    } label: {
                        Label(L10n.ui("徒步云同步"), systemImage: "icloud")
                    }
                    .accessibilityIdentifier("hiking.sync.settings")
                }
                NavigationLink {
                    HikingLocationPrivacyView()
                } label: {
                    Label(L10n.ui("定位与隐私"), systemImage: "hand.raised")
                }
            }
        }
        .navigationTitle(L10n.text("settings.title", fallback: "设置"))
    }

    private var accountTrailingText: String {
        guard let session, !session.isDeviceAccount else {
            return L10n.text("settings.account.device_not_linked", fallback: "未登录")
        }
        return session.accountLabel
    }
}
