import SwiftUI

nonisolated struct HikingPlanningActions: Sendable {
    var api: DestinationAPI?
    var start: @MainActor @Sendable (String, String?, HikingPublishedRoute?) -> Void = { _, _, _ in }
    var signIn: @MainActor @Sendable () -> Void = {}
    var signInForPlan: @MainActor @Sendable (String) -> Void = { _ in }
    var signInForDraft: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    @Entry var hikingPlanningActions = HikingPlanningActions()
}

enum HikingPlanLink: Hashable {
    case plan(UUID)
    case invite(String)
    case savedGuestDraft

    init?(url: URL) {
        guard url.scheme?.lowercased() == "hiking", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        let parts = url.pathComponents.dropFirst()
        guard parts.count == 1, let id = parts.first else { return nil }
        switch url.host?.lowercased() {
        case "plan":
            guard let uuid = UUID(uuidString: id) else { return nil }
            self = .plan(uuid)
        case "invite":
            guard id.wholeMatch(of: /[0-9a-f-]{36}\.[0-9a-f]{64}/) != nil else { return nil }
            self = .invite(id)
        default:
            return nil
        }
    }
}

struct HikingPlanInviteView: View {
    let token: String
    let actions: HikingPlanningActions
    @State private var preview: Preview?
    @State private var planID: String?
    @State private var loading = true
    @State private var redeeming = false
    @State private var error: String?

    private struct Request: Encodable { let token: String }
    private struct Receipt: Decodable { let planId: String }
    private struct Preview: Decodable {
        let title: String
        let startsAt: String?
        let timezone: String
        let publicMeetArea: String
        let routeTitle: String?
    }

    var body: some View {
        List {
            if loading { ProgressView(L10n.ui("读取同行邀请…")) }
            if let preview {
                Section {
                    Text(preview.title).font(.title3.bold())
                    if let route = preview.routeTitle { Label(route, systemImage: "map") }
                    if let stamp = preview.startsAt, let date = HikingPlanDate.parse(stamp) {
                        let zone = TimeZone(identifier: preview.timezone) ?? .current
                        Label(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)),
                              systemImage: "calendar")
                    }
                    if !preview.publicMeetArea.isEmpty { Label(preview.publicMeetArea, systemImage: "mappin") }
                } footer: {
                    Text(L10n.ui("获得发起人批准后，可在行前卡查看准确集合点。"))
                }
                if actions.api?.accountID == nil {
                    Button(L10n.ui("登录查看计划"), systemImage: "person.crop.circle", action: actions.signIn)
                } else if let planID, let api = actions.api {
                    NavigationLink(L10n.ui("打开同行计划")) {
                        HikingPlanDetailView(api: api, planID: planID, onStart: actions.start, onSignIn: actions.signIn)
                    }
                } else {
                    Button(L10n.ui("接受邀请并查看计划"), systemImage: "person.2") {
                        Task { await redeem() }
                    }
                    .disabled(redeeming)
                }
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
                if preview == nil { Button(L10n.ui("重新加载")) { Task { await load() } } }
            }
        }
        .navigationTitle(L10n.ui("同行邀请"))
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: token) { await load() }
        .onChange(of: actions.api?.accountID) { _, _ in planID = nil }
    }

    private func load() async {
        guard let api = actions.api else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            preview = try await api.send("invites/preview/", method: "POST", body: Request(token: token))
        } catch DestinationAPIError.http(410, _) {
            error = L10n.ui("邀请已过期或撤销，请向发起人索取新链接。")
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func redeem() async {
        guard let api = actions.api, api.accountID != nil else { return }
        redeeming = true
        error = nil
        defer { redeeming = false }
        do {
            let receipt: Receipt = try await api.send("invites/redeem/", method: "POST", body: Request(token: token),
                                                      authenticated: true)
            guard api.accountID == actions.api?.accountID else { return }
            planID = receipt.planId
        } catch DestinationAPIError.http(410, _) {
            preview = nil
            error = L10n.ui("邀请已过期或撤销，请向发起人索取新链接。")
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
