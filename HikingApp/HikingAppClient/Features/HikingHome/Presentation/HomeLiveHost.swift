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
            .onChange(of: live.sharing.warning) { _, value in
                if let value { live.notice = value; live.sharing.warning = nil }
            }
            .onChange(of: phase) { if phase == .background { live.suspend() } }
            .onChange(of: live.room?.revision) { live.sharing.stop() }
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
            .task(id: "\(place?.id ?? "")-\(runtime.destinationAPI.accountID ?? 0)-\(reconnect)-\(phase == .background)") {
                guard phase != .background, let place, runtime.destinationAPI.accountID != nil,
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
            .task(id: "\(live.room?.id ?? "")-\(live.room?.revision ?? 0)-\(showPeople)-\(phase == .background)") {
                guard phase != .background, showPeople, let place,
                      live.room?.destinationId?.caseInsensitiveCompare(place.id) == .orderedSame else { return }
                guard live.canShareInPlace else {
                    routesVisibility.receive([], now: live.locationTime)
                    return
                }
                await live.monitor { people, now in
                    routesVisibility.receive(people, now: now)
                }
            }
    }
}
