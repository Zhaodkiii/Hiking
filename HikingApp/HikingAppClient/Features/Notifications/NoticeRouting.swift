import SwiftUI

struct NoticeWake: Hashable {
    let owner: Int64?
    let login: Date?
    let ready: Bool
    let phase: ScenePhase
    let online: Bool
    let reachable: Bool
}

struct NoticeOverlay: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var hub = NoticeHub.shared
    @State private var interacting = false
    var body: some View {
        VStack {
            if hub.current?.resolving == true {
                ProgressView(L10n.ui("正在核验通知")).padding().background(.regularMaterial, in: .rect(cornerRadius: 18))
            } else if let message = hub.message {
                HStack {
                    Text(message)
                    Spacer()
                    Button(L10n.ui("关闭")) { hub.message = nil }
                }.padding().background(.regularMaterial, in: .rect(cornerRadius: 18))
                    .task(id: message) {
                        do { try await Task.sleep(for: .seconds(6)) } catch { return }
                        if !voiceOver { hub.message = nil }
                    }
            } else if let banner = hub.banner {
                HStack {
                    Button {
                        hub.tapBanner(banner)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(banner.title).font(.headline)
                                Text(banner.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "bell.badge.fill").foregroundStyle(.tint)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    Button(L10n.ui("关闭"), systemImage: "xmark.circle.fill") { hub.dismissBanner(banner.id) }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.regularMaterial, in: .rect(cornerRadius: 18))
                .shadow(color: .black.opacity(0.09), radius: 9, y: 5)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 1).onChanged { _ in interacting = true }
                        .onEnded { movement in
                            interacting = false
                            if movement.translation.height < -20 { hub.dismissBanner(banner.id) }
                        }
                )
                .task(id: banner.id) {
                    do {
                        try await Task.sleep(for: .seconds(4))
                        while interacting { try await Task.sleep(for: .seconds(1)) }
                    } catch { return }
                    if hub.banner?.id == banner.id && !voiceOver { hub.dismissBanner(banner.id) }
                }
                .transition(reducedMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reducedMotion ? nil : .snappy, value: hub.banner?.id)
        .padding(.horizontal, 12).padding(.top, 8)
    }
}

struct NoticeDestinationView: View {
    let link: NoticeLink
    let api: DestinationAPI
    let planning: HikingPlanningActions
    let signIn: () -> Void
    let chooseRoute: (HikingPublishedRoute) -> Void
    @State private var route: HikingPublishedRoute?
    @State private var unavailable = false
    var body: some View {
        Group {
            switch link.kind {
            case "chat":
                HikingChatConversation(roomID: link.target)
            case "requests":
                ChatMessageRequests()
            case "trail":
                NoticeTrailTeamView(planID: link.target)
            case "approval":
                NoticeApprovalView(api: api, planID: link.target)
            case "plan":
                HikingPlanDetailView(
                    api: api, planID: link.target, onStart: planning.start, onSignIn: signIn,
                    cancellationNoticeID: link.notice.isEmpty ? nil : link.notice)
            case "invite":
                OutingInboxView(api: api, focusID: link.target)
            case "profile":
                HikingUserPage(api: api, id: link.target, selectRoute: chooseRoute)
            case "route":
                Group {
                    if let route {
                        HikingPublishedRouteView(api: api, initial: route, selectRoute: chooseRoute)
                    } else if unavailable {
                        ContentUnavailableView(L10n.ui("线路暂时不可用"), systemImage: "map")
                    } else {
                        ProgressView(L10n.ui("正在核验线路"))
                    }
                }
                .task {
                    do { route = try await api.routeMetadata(routeID: link.target) } catch { unavailable = true }
                }
            case "service":
                ServiceNoticeDetail(id: link.target)
            case "settings":
                NoticeSettingsView(signIn: signIn)
            default:
                NoticeCenterView()
            }
        }
    }
}

/// Team requests are owned by map chat, not by ordinary scheduled plans.
/// Read-only navigation never binds the live recording, follows a route or shares GPS.
struct NoticeTrailTeamView: View {
    let planID: String
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var session = TrailTeamSession()
    @State private var panel: TeamPanel?
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        Group {
            if let team = session.team, team.id == planID {
                TeamDetailsView(
                    session: session, value: team, recordingMode: false, push: { panel = $0 }, focus: { _ in })
            } else if loading {
                ProgressView(L10n.ui("正在核验队伍信息"))
            } else {
                ContentUnavailableView {
                    Label(L10n.ui("当前队伍不可用"), systemImage: "person.2.slash")
                } description: {
                    Text(L10n.ui("请检查网络或确认你仍在队伍中。"))
                } actions: {
                    Button(L10n.ui("重试")) { attempt += 1 }
                    Button(L10n.ui("返回消息")) { dismiss() }
                }
            }
        }
        .sheet(item: $panel) { page in
            TeamPanelView(
                panel: page, team: session, enter: { _ in }, focus: { _ in }, follow: { _ in }, recordingMode: false)
        }
        .task(id: "\(planID)-\(attempt)-\(phase)") {
            guard phase == .active else { return }
            loading = true
            defer { loading = false }
            session.bind(runtime, recording: false)
            do {
                let team = try await session.fetch(planID: planID)
                try Task.checkCancellation()
                session.enter(team)
            } catch is CancellationError {} catch {
                panel = nil
                session.close()
            }
        }
        .onDisappear { session.close() }
    }
}

struct NoticeApprovalView: View {
    let api: DestinationAPI
    let planID: String
    @State private var plan: HikingPlan?
    @State private var attempt = 0
    @State private var unavailable = false
    var body: some View {
        Group {
            if let plan {
                HikingPlanOrganizerView(api: api, initial: plan)
            } else if unavailable {
                ContentUnavailableView {
                    Label(L10n.ui("暂时无法管理报名"), systemImage: "person.2.slash")
                } description: {
                    Text(L10n.ui("请检查网络或确认你仍有管理权限。"))
                } actions: {
                    Button(L10n.ui("重新检查")) { attempt += 1 }
                }
            } else {
                ProgressView(L10n.ui("正在核验管理权限"))
            }
        }
        .task(id: attempt) {
            unavailable = false
            do {
                let value = try await api.plan(planID)
                try Task.checkCancellation()
                guard value.id == planID, value.allowedActions.contains("manage") else {
                    unavailable = true
                    return
                }
                plan = value
            } catch is CancellationError {} catch { unavailable = true }
        }
    }
}
