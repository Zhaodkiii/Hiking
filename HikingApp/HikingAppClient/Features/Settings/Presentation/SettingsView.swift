import SwiftUI

struct SettingsView: View {
    @ObservedObject var accountManagementViewModel: AccountManagementViewModel
    let session: UserSession?
    let onAccountEntryTap: () -> Void
    var destinationAPI: DestinationAPI? = nil
    var adminCapabilities: [String] = []

    var body: some View {
        List {
            if let destinationAPI {
                Section("管理") {
                    NavigationLink {
                        HikingDestinationManagementView(api: destinationAPI, capabilities: adminCapabilities)
                    } label: {
                        Label("目的地管理", systemImage: "mappin.and.ellipse")
                    }
                }
            }
            Section(L10n.text("settings.section.account", fallback: "账户")) {
                Button(action: onAccountEntryTap) {
                    HStack {
                        Label(
                            L10n.text("settings.account_management", fallback: "账户管理"),
                            systemImage: "person.crop.circle"
                        )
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
            }

        }
        .navigationTitle(L10n.text("settings.title", fallback: "设置"))
    }

    private var accountTrailingText: String {
        guard let session, !session.isDeviceAccount else {
            return L10n.text("settings.account.device_not_linked", fallback: "未登录")
        }
        if session.displayName.isEmpty == false {
            return session.displayName
        }
        return session.email
    }
}
