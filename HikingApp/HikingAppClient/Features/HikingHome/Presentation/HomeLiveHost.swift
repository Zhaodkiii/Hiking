import SwiftUI

/// Room discovery is independent of route loading. Never wait on the socket
/// to show the destination, or start a recording or location lease on entry.
struct HomeLiveHost: ViewModifier {
    @Bindable var live: RecordingLiveSession
    let place: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @Binding var directTarget: OutingPerson?
    @Binding var connection: String?
    let reconnect: Int
    let showPeople: Bool
    @Binding var routesVisibility: LiveRouteVisibility
    let viewingDetail: () -> Bool
    let exit: () -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @Environment(\.recordingMapPresented) private var covered

    func body(content: Content) -> some View {
        content
            .navigationDestination(isPresented: $live.showingChat) {
                if let roomID = live.roomID {
                    ConversationPage(roomID: roomID, session: live.session, map: false, pushed: true,
                                     destination: place, routes: routes, selectRoute: selectRoute,
                                     showingOtherPage: $live.showingChat)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
            .navigationDestination(item: $live.member) { author in
                if let room = live.room {
                    ChatProfilePage(room: room, author: author, selectRoute: selectRoute, onBlocked: exit)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
            .navigationDestination(item: $live.privateRoom) { target in
                HikingChatConversation(roomID: target.id, outing: directTarget)
                    .toolbar(.visible, for: .navigationBar)
            }
            .confirmationDialog(L10n.ui("放弃未发送的图片并退出现场？"), isPresented: $live.confirmingExit, titleVisibility: .visible) {
                Button(L10n.ui("放弃图片并退出"), role: .destructive) { live.discardPhoto(); exit() }
                Button(L10n.ui("取消"), role: .cancel) {}
            }
            .chatNotice($live.notice)
            .modifier(MapPresenceHost(live: live, enabled: showPeople && place != nil,
                                      receive: { people, now in routesVisibility.receive(people, now: now) }))
            .onChange(of: runtime.destinationAPI.accountID) { live.leave() }
            .onDisappear {
                // A child push cancels the monitor task, but does not end this room.
                guard !live.mapCovered, !viewingDetail() else { return }
                if live.privateRoom != nil {
                    live.suspend()
                } else {
                    live.leave()
                }
            }
            .task(id: "\(place?.id ?? "")-\(runtime.destinationAPI.accountID ?? 0)-\(reconnect)-\(covered)-\(phase == .background)") {
                guard !covered, phase != .background, let place, runtime.destinationAPI.accountID != nil,
                      live.room == nil else { return }
                connection = nil
                do {
                    if runtime.disabled { await runtime.retryService() }
                    try Task.checkCancellation()
                    if let saved = live.lastPlace, live.roomID == saved.id,
                       saved.destinationId.caseInsensitiveCompare(place.id) == .orderedSame {
                        try await runtime.open(roomID: saved.id)
                        return
                    }
                    let page = try await runtime.destinationAPI.discoverRooms(["destination_id": place.id])
                    try Task.checkCancellation()
                    guard let room = page.items.first(where: {
                        $0.destinationId.caseInsensitiveCompare(place.id) == .orderedSame
                    }) else {
                        connection = L10n.ui("现场聊天暂未开放 · 重试")
                        return
                    }
                    try await live.enter(room, runtime: runtime)
                } catch {
                    if !Task.isCancelled { connection = L10n.ui("现场连接失败 · 重试") }
                }
            }
    }
}

/// Team browsing never registers a recording, requests GPS, or opens a sharing lease.
private struct HomeTeamRoom: Identifiable, Hashable {
    let id: String
}

struct HomeMapTeams: ViewModifier {
    @Bindable var live: RecordingLiveSession
    let destinationID: String?
    @Environment(ChatRuntime.self) private var runtime
    @State private var pending: HomeTeamRoom?
    @State private var room: HomeTeamRoom?

    private var panel: Binding<TeamPanel?> {
        Binding(get: {
            if case .team(let panel) = live.sheet { return panel }
            return nil
        }, set: { if $0 == nil { live.dismissTeamSheet() } })
    }

    func body(content: Content) -> some View {
        content
            .task(id: runtime.destinationAPI.accountID) { live.team.bind(runtime, recording: false) }
            .onChange(of: destinationID) {
                live.dismissTeamSheet()
                pending = nil
            }
            .sheet(item: panel, onDismiss: {
                live.resetSheetPresentation()
                if pending != nil { live.leave() }
                room = pending
                pending = nil
            }) { panel in
                TeamPanelView(panel: panel, team: live.team, enter: { id in
                    let info = try await live.team.fetch(planID: id)
                    try Task.checkCancellation()
                    live.team.enter(info)
                }, focus: live.focus, follow: { _ in }, recordingMode: false, live: live,
                openMap: { pending = HomeTeamRoom(id: $0) })
                .task {
                    live.team.bind(runtime, recording: false)
                    await live.team.run()
                }
            }
            .navigationDestination(item: $room) { target in
                HikingChatConversation(roomID: target.id, startOnTeamMap: true)
                    .toolbar(.visible, for: .navigationBar)
            }
            .onChange(of: runtime.destinationAPI.accountID) {
                room = nil
                pending = nil
                live.resetSheetPresentation()
                live.team.close()
            }
    }
}
