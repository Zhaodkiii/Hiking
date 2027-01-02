import SwiftUI

struct HikingChatConversation: View {
    let roomID: String
    private let outing: OutingPerson?
    private let invitationID: String?
    private let startsOnTeamMap: Bool
    @State private var session = ConversationSession()
    @State private var showingOtherPage = false

    init(roomID: String, outing: OutingPerson? = nil, invitationID: String? = nil, startOnTeamMap: Bool = false) {
        self.roomID = roomID
        self.outing = outing
        self.invitationID = invitationID
        startsOnTeamMap = startOnTeamMap
    }

    var body: some View {
        page(map: startsOnTeamMap, pushed: false)
            .navigationDestination(isPresented: $showingOtherPage) {
                page(map: !startsOnTeamMap, pushed: true)
            }
    }

    private func page(map: Bool, pushed: Bool) -> some View {
        ConversationPage(roomID: roomID, session: session, map: map, pushed: pushed,
                         destination: nil, routes: [], selectRoute: nil,
                         showingOtherPage: $showingOtherPage, outing: outing, invitationID: invitationID)
    }
}

/// The room owns the socket and location lease across its map, chat and detail pages.
@MainActor @Observable final class ConversationSession {
    var draftReply: ChatMessage?
    var focusMessage: ChatMessage?
    var viewingImage = false

    let sharing = ChatPublicShare()
    var managedByRecording = false
    private var visiblePages = Set<UUID>()

    func appear(_ page: UUID) { visiblePages.insert(page) }

    func disappear(_ page: UUID, runtime: ChatRuntime, roomID: String, covered: Bool = false) {
        visiblePages.remove(page)
        guard !managedByRecording, !covered, !viewingImage, visiblePages.isEmpty else { return }
        Task { @MainActor in
            await Task.yield()
            guard visiblePages.isEmpty else { return }
            sharing.stop()
            if runtime.activeRoom?.id == roomID { runtime.close() }
        }
    }
}

struct ConversationPage: View {
    let roomID: String
    let session: ConversationSession
    let map: Bool
    let pushed: Bool
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @Binding var showingOtherPage: Bool
    var outing: OutingPerson? = nil
    var invitationID: String? = nil
    @State private var pair = OutingConversation()
    var recording: HikingRecordingSession? = nil
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var pageID = UUID()
    @State private var composing = false
    @State private var showDanmaku = true
    private var sharing: ChatPublicShare { session.sharing }
    @State private var loading = true
    @State private var failure: String?
    @State private var member: ChatAuthor?
    private var covered: Bool {
        liveMapRoom != nil || member != nil || details != nil || (!pushed && showingOtherPage)
    }
    @State private var report: ChatMessage?
    @State private var confirmDiscard = false
    @State private var pendingSwitch: ChatRoom?
    @State private var visible = false
    private var reply: Binding<ChatMessage?> {
        Binding(get: {
            guard session.draftReply?.roomId == roomID else { return nil }
            return session.draftReply
        }, set: { value in
            if value == nil || value?.roomId == roomID { session.draftReply = value }
        })
    }
    private var mustConfirmExit: Bool { !pushed && hasUnsentImage }
    private var hasUnsentImage: Bool {
        guard let draft = runtime.imageDraft(for: roomID) else { return false }
        return draft.phase != .sending
    }
    @State private var mention: String?
    @State private var history: ChatArchiveTarget?
    @State private var direct: ChatRoom?
    @State private var directTarget: OutingPerson?
    @State private var sourceRoom: ChatRoom?
    @State private var details: ChatRoom?
    @Environment(\.recordingMapPresented) private var recordingPresented
    @State private var liveMapRoom: ChatRoom?
    @State private var requestedMap = false
    @Environment(\.appFeedback) private var feedback
    @State private var jump = 0
    @State private var firstUnread: String?
    @State private var attempt = UUID()

    var body: some View {
        Group {
            if let room = runtime.activeRoom, room.id == roomID, !loading {
                conversation(room)
            } else if loading {
                ProgressView(L10n.ui("正在打开会话"))
            } else {
                ContentUnavailableView {
                    Label(L10n.ui("无法打开会话"), systemImage: "bubble.left")
                } description: {
                    Text(failure ?? runtime.lastError ?? L10n.ui("会话权限已更新，请重新加载。"))
                } actions: {
                    Button(L10n.ui("重新加载")) { attempt = UUID() }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(mustConfirmExit)
        .toolbar {
            if mustConfirmExit {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.ui("返回"), systemImage: "chevron.backward") { confirmDiscard = true }
                }
            }
        }
        .confirmationDialog(L10n.ui("放弃未发送图片？"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(L10n.ui("放弃图片并继续"), role: .destructive) {
                runtime.removeImage(in: roomID)
                if let pendingSwitch {
                    self.pendingSwitch = nil
                    openDirect(pendingSwitch)
                } else { dismiss() }
            }
            Button(L10n.ui("取消"), role: .cancel) { pendingSwitch = nil; directTarget = nil }
        }
        .environment(\.chatImageSession, session)
        .navigationDestination(item: $direct) { target in HikingChatConversation(roomID: target.id, outing: directTarget) }
        .onChange(of: direct?.id) { old, new in
            if old != nil && new == nil { directTarget = nil; attempt = UUID() }
        }
        .navigationDestination(item: $member) { person in
            if let room = sourceRoom {
                ChatProfilePage(room: room, author: person, selectRoute: selectRoute, onBlocked: {
                    reply.wrappedValue = nil
                    if runtime.activeRoom?.id == roomID { runtime.close() }
                })
            }
        }
        .navigationDestination(item: $details) { room in
            ChatRoomDetails(room: room, initial: destination, selectRoute: selectRoute,
                            showMap: { requestedMap = true })
        }
        .navigationDestination(item: $liveMapRoom) { room in
            HikingLiveMapPage(destinationID: room.destinationId, destination: destination, routes: routes,
                              selectRoute: selectRoute)
        }
        .task(id: attempt) { await load() }
        .onChange(of: recordingPresented) { _, presented in
            if visible && !presented && runtime.activeRoom?.id != roomID { attempt = UUID() }
        }
        .task(id: phase == .active && !recordingPresented) {
            guard phase == .active, !recordingPresented else { return }
            while !Task.isCancelled {
                guard !loading, let room = runtime.activeRoom, room.id == roomID else {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                await runtime.refreshPortraits(in: room)
                try? await Task.sleep(for: .seconds(45))
            }
        }
        .onAppear {
            visible = true
            NoticeHub.shared.visibleRoom = roomID
            session.appear(pageID)
            if requestedMap { requestedMap = false; switchPage() }
            if !map, !loading, runtime.activeRoom?.id != roomID { attempt = UUID() }
        }
        .onDisappear {
            visible = false
            if NoticeHub.shared.visibleRoom == roomID { NoticeHub.shared.visibleRoom = nil }
            session.disappear(pageID, runtime: runtime, roomID: roomID, covered: covered)
        }
        .onChange(of: NoticeHub.shared.focus) { _, link in
            // The focus task can already have presented this exact historical anchor.
            guard let link, link.target != roomID || history?.anchor != link.anchor else { return }
            history = nil
        }
        .onChange(of: runtime.activeRoom?.id) { _, id in
            if id != roomID { sharing.stop() }
        }
        .onChange(of: phase) { _, value in if value == .background { sharing.stop() } }
        .onChange(of: runtime.lastError) { _, value in
            if let value, runtime.activeRoom?.id == roomID {
                feedback.error(value, source: "chat.conversation")
                runtime.lastError = nil
            }
        }
    }

    private func load() async {
        if runtime.activeRoom?.id == roomID, !loading, failure == nil { return }
        loading = true
        failure = nil
        do {
            if runtime.activeRoom?.id != roomID || !pushed {
                try await runtime.open(roomID: roomID)
            }
            try Task.checkCancellation()
            guard let room = runtime.activeRoom, room.id == roomID else { throw ChatFailure.stale }

            sourceRoom = room
            firstUnread = runtime.unreadMarker(in: roomID)
            if !map, invitationID == nil, NoticeHub.shared.focus?.target != roomID, let firstUnread,
               !runtime.messages.contains(where: { $0.id == firstUnread }) {
                let position = await runtime.locate(firstUnread, in: roomID, published: nil)
                if case .archive = position, !Task.isCancelled, NoticeHub.shared.focus == nil {
                    history = ChatArchiveTarget(anchor: firstUnread)
                }
            }
        } catch { failure = runtime.offline ? L10n.ui("联网后可继续查看") : error.localizedDescription }
        loading = false
    }

    private func conversation(_ room: ChatRoom) -> some View {
        VStack(spacing: 0) {
            if map && room.team != nil && room.state == "open" {
                TeamMapChannel(room: room, sharing: sharing, onMention: { mention = $0 }, onProfile: { member = $0 },
                              more: AnyView(moreActions(room)), showDanmaku: $showDanmaku,
                              comments: AnyView(LiveMapComments(enabled: showDanmaku,
                                                               open: switchPage, inset: 0,
                                                               session: session,
                                                               inspect: { member = $0 })),
                              chatBar: AnyView(mapBar(room)), composing: composing,
                              showingChat: session.viewingImage || covered)
                    .environment(\.openOutingChat, { target, person in
                        directTarget = person
                        openDirect(target)
                    })
            } else {
                if let recording, room.teamEnded != true {
                    RecordingLiveChatStatus(recording: recording, sharing: sharing)
                } else if sharing.request != nil && room.teamEnded != true {
                    HikingLiveSharing(sharing: sharing).frame(maxWidth: 260).padding(.vertical, 4)
                }
                if runtime.connectionDelayed || runtime.offline {
                    connectionWarning
                        .preference(key: PageOfflineStatus.self, value: runtime.offline)
                }
                if room.type == "team", room.teamEnded != true {
                    ChatPinnedCardBar(room: room)
                }
                if let peer = room.peer, let left = peer.remaining, left > 0, room.chatAllowsSend {
                    Text(L10n.ui("对方回复前还可发送 {1} 条消息", "\(left)"))
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        .padding(.vertical, 8).background(Color.blue.opacity(0.06))
                } else if room.peer?.chatMode == "reply_available" && room.chatAllowsSend {
                    Text(L10n.ui("回复后，双方可继续聊天")).font(.footnote).foregroundStyle(.secondary).padding(8)
                }
                if room.type == "direct" {
                    OutingChatHeader(model: pair, focus: invitationID)
                }
                ChatTimelineView(room: room, firstUnread: firstUnread.flatMap { runtime.unreadMarker(in: room.id, entry: $0) }, focus: invitationID, session: session, visible: visible, jump: jump,
                                 canMarkRead: visible && !recordingPresented && details == nil && liveMapRoom == nil && !session.viewingImage && phase == .active && (pushed || !showingOtherPage) &&
                                     member == nil && report == nil && history == nil,
                                 inspect: { member = $0 }, reply: { reply.wrappedValue = $0 }, report: { report = $0 },
                                 context: { history = .init(anchor: $0) }) {
                    VStack(spacing: 0) {
                        if room.type == "direct", room.chatAllowsSend, room.peer?.canInvite != false, let target = pair.invitable {
                            VStack(spacing: 5) {
                                Text(L10n.ui("发送即表示你同意两人同行")).font(.caption).foregroundStyle(.secondary)
                                Button { pair.act("invite", id: target.id, revision: target.revision, runtime: runtime) } label: {
                                    Label(L10n.ui("邀请同行"), systemImage: "person.2")
                                }.buttonStyle(OutingButton()).disabled(pair.busy)
                            }.padding(.horizontal).padding(.vertical, 6)
                        }
                        if room.chatAllowsSend {
                            ChatComposer(room: room, sharing: sharing, reply: reply, mention: $mention) { jump += 1 }
                        } else {
                            VStack {
                                if let peer = room.peer, peer.chatMode == "waiting", !room.capabilities.contains("muted") {
                                    Text(L10n.ui("等待对方回复后可继续聊天"))
                                } else {
                                    Text(room.chatRestriction)
                                }
                            }
                            .font(.subheadline).frame(maxWidth: .infinity).padding()
                            .background(ChatConversationPalette.paper, ignoresSafeAreaEdges: .bottom)
                        }
                    }
                }
                .environment(pair)
                .environment(\.chatImageRecording, recording)
                .environment(\.chatImageSharing, sharing)
            }
        }
        .ignoresSafeArea(map && room.type != "direct" && room.state == "open" ? [] : .keyboard, edges: .bottom)
        .task(id: room.type == "direct" ? "\(phase)-\(runtime.messages.filter { $0.outing == true }.map { $0.id + String($0.version) })" : "") {
            guard room.type == "direct", phase == .active,
                  outing != nil || invitationID != nil || room.peer?.canInvite == true ||
                    runtime.messages.contains(where: { $0.outing == true }) else { return }
            await pair.refresh(room: room.id, target: outing?.id, runtime: runtime)
        }
        .onChange(of: pair.sentID) { jump += 1 }
        .onChange(of: sharing.request, initial: true) {
            sharing.runIfNeeded(room: room, runtime: runtime)
        }
        .onChange(of: room.revision) { sharing.stop() }
        .onChange(of: sharing.warning) { _, message in
            if let message { feedback.warning(message, source: "chat.conversation"); sharing.warning = nil }
        }
        .navigationTitle(room.title)
        .toolbar {
            if !map || room.type == "direct" || room.state != "open" {
                ToolbarItem(placement: .principal) {
                    Button {
                        sourceRoom = room
                        if room.type == "direct" { member = room.peer?.author }
                        else { details = room }
                    } label: {
                        HStack(spacing: 7) {
                            if let peer = room.peer {
                                ChatPortrait(name: peer.author.name, url: peer.author.avatarUrl, size: 32, look: peer.author.avatarLook)
                            }
                            VStack(spacing: 1) {
                                Text(room.title).font(.headline)
                                Text(subtitle(room)).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                        }.frame(minHeight: 44)
                    }.buttonStyle(.plain)
                    .accessibilityHint(room.type == "direct" ? L10n.ui("查看个人主页") : L10n.ui("查看群详情"))
                    .accessibilityIdentifier(room.type == "direct" ? "chat.profile" : "chat.details")
                }
                if room.type != "direct" && room.state == "open" {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.ui("进入现场地图"), systemImage: "map", action: switchPage)
                            .accessibilityIdentifier("chat.toggleMap")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu(L10n.ui("更多"), systemImage: "ellipsis") { moreActions(room) }
                }
            }
        }
        .onChange(of: room) { sourceRoom = room }
        .sheet(item: $report) { ChatReportView(message: $0) }
        .sheet(item: $history) { ChatArchive(room: room, anchor: $0.anchor)
            .environment(\.chatImageRecording, recording)
            .environment(\.chatImageSharing, sharing)
        }
        .onChange(of: runtime.messages) { _, messages in
            if let target = reply.wrappedValue, runtime.activeRoom?.id == roomID {
                let updated = messages.first { $0.id == target.id && $0.kind != "revoked" && $0.kind != "withdrawn" }
                if updated != target { reply.wrappedValue = updated }
            }
        }
    }

    private var connectionWarning: some View {
        Label(runtime.offline ? L10n.ui("当前离线，仅显示本机已有消息") : L10n.ui("实时连接恢复中"), systemImage: "wifi.exclamationmark")
            .font(.caption).foregroundStyle(ChatConversationPalette.muted)
            .padding(5).background(ChatConversationPalette.paper, in: .capsule)
    }

    @ViewBuilder private func moreActions(_ room: ChatRoom) -> some View {
        Button(L10n.ui("聊天记录"), systemImage: "clock") { history = .init(anchor: nil) }
        NavigationLink { NoticeRoomPolicy(room:room) } label: { Label(L10n.ui("会话提醒"),systemImage:"bell") }
        if let peer = room.peer {
            Button(L10n.ui("查看个人主页"), systemImage: "person") { member = peer.author }
        }
        if let team = room.team, room.teamEnded != true, !team.members.isEmpty {
            Menu(L10n.ui("队员")) {
                ForEach(team.members) { person in Button(person.name) { member = person } }
            }
        }
        if room.type == "destination" {
            let following = runtime.threads.first { $0.id == roomID }?.followed == true
            Button(following ? L10n.ui("取消关注") : L10n.ui("关注地点群")) { follow(!following) }
        }
    }

    private func subtitle(_ room: ChatRoom) -> String {
        if room.teamEnded == true { return L10n.ui("队伍已结束 · 只读") }
        if let team = room.team { return L10n.ui("队伍群聊 · {1} 人", "\(team.members.count)") }
        if let peer = room.peer { return peer.isMutual ? L10n.ui("互相关注") : peer.hasDialogue ? L10n.ui("私聊") : L10n.ui("陌生人") }
        return L10n.ui("地点群聊")
    }

    private func openDirect(_ target: ChatRoom) {
        if hasUnsentImage {
            pendingSwitch = target
            confirmDiscard = true
        } else {
            sharing.stop()
            direct = target
        }
    }

    private func switchPage() {
        if pushed && recording != nil { showingOtherPage = false }
        else if pushed { dismiss() }
        else if let room = sourceRoom, room.type == "destination" {
            sharing.stop()
            liveMapRoom = room
        } else { showingOtherPage = true }
    }

    private func mapBar(_ room: ChatRoom) -> some View {
        MapMessageBar(room: room, session: session, mention: $mention, composing: $composing,
                      showDanmaku: $showDanmaku, open: switchPage)
    }

    private func follow(_ value: Bool) {
        Task {
            do {
                let _: ChatThread = try await runtime.api.patch("rooms/\(roomID)/me/", body: ChatSetThreadBody(
                    followed: value, expectedRevision: runtime.threads.first { $0.id == roomID }?.revision))
                try await runtime.refreshThreads()
            } catch DestinationAPIError.http(409, _) {
                try? await runtime.refreshThreads()
                feedback.warning(L10n.ui("关注状态已更新，请确认后重试。"), source: "chat.conversation")
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.conversation") } }
        }
    }
}

struct ChatUnreadPosition {
    private(set) var first: String?
    private(set) var count = 0
    mutating func append(_ id: String) {
        first = first ?? id
        count += 1
    }
}

/// Layout changes (keyboard, wrapping, insertions) do not mean the reader
/// scrolled away. Only a gesture or an explicit navigation target detaches the tail.
struct ChatTailPosition {
    enum Distance {
        case bottom, near, away
        init(gap: CGFloat) {
            self = gap <= 14 ? .bottom : gap < 76 ? .near : .away
        }
    }

    // UIKit and accessibility can scroll without an interactive SwiftUI phase.
    // Distinguish an offset change from layout growth, without publishing every pixel.
    struct Sample: Equatable {
        let distance: Distance
        let content: CGFloat
        let viewport: CGFloat
        let band: Int

        init(content: CGFloat, viewport: CGFloat, offset: CGFloat) {
            distance = Distance(gap: content - viewport - offset)
            self.content = content.rounded()
            self.viewport = viewport.rounded()
            band = Int((offset / 64).rounded(.down))
        }

        func movedIntoHistory(from old: Sample?) -> Bool {
            guard let old, distance == .away, content == old.content, viewport == old.viewport else { return false }
            return old.distance != .away || band < old.band
        }
    }

    private(set) var following = true
    private(set) var distance: Distance?
    private var dragging = false
    var atBottom: Bool { distance == .bottom }
    var showsReturn: Bool { !following && distance == .away }

    mutating func measure(_ value: Distance) {
        distance = value
        if value == .bottom { following = true }
        else if dragging { following = false }
    }

    mutating func gesture(_ active: Bool) {
        dragging = active
        if active, distance != nil, !atBottom { following = false }
    }

    mutating func navigateToHistory() { following = false }
    mutating func follow() { following = true }
}

struct ChatPreviewAnchor {
    let key: String
    let offset: CGFloat
    let followsTail: Bool

    init?(key: String, frame: CGRect?, followsTail: Bool) {
        guard let frame, frame.height > 0, frame.minY.isFinite else { return nil }
        self.key = key
        offset = frame.minY
        self.followsTail = followsTail
    }

    func needsRestore(current: CGRect?) -> Bool {
        guard let current else { return true }
        return abs(current.minY - offset) > 2
    }
}

@MainActor final class ChatTimelineViewport {
    weak var controller: ChatSurfaceController?
    var previewAnchor: ChatPreviewAnchor?
}

struct ChatPreviewCapture {
    let viewport: ChatTimelineViewport

    @MainActor func callAsFunction(_ key: String) {
        viewport.previewAnchor = viewport.controller?.capture(key)
    }
}

struct ChatTimelineView<Bottom: View>: View {
    let room: ChatRoom
    let firstUnread: String?
    let focus: String?
    let session: ConversationSession
    let visible: Bool
    let jump: Int
    let canMarkRead: Bool
    let inspect: (ChatAuthor) -> Void
    let reply: (ChatMessage) -> Void
    let report: (ChatMessage) -> Void
    let context: (String) -> Void
    @ViewBuilder let bottom: () -> Bottom
    @Environment(ChatRuntime.self) private var runtime
    @Environment(OutingConversation.self) private var pair
    @Environment(\.chatImageSharing) private var sharing
    @Environment(\.chatImageRecording) private var recording
    @State private var viewport = ChatTimelineViewport()
    @State private var recordingPhoto: ChatPreviewSelection?
    @State private var atBottom = false
    @State private var target: ChatScrollRequest?
    @Environment(\.appFeedback) private var feedback
    @State private var loading = false
    @State private var highlighted: String?

    private var savedID: String? {
        guard focus == nil, firstUnread == nil else { return nil }
        return runtime.anchor(for: room.id)
    }

    private var start: ChatScrollRequest? {
        guard let id = focus ?? firstUnread ?? savedID,
              let row = runtime.messages.first(where: { $0.id == id }) else { return nil }
        let offset = id == savedID ? CGFloat(runtime.anchorOffset(for: room.id)) : 0
        return ChatScrollRequest(key: row.liveKey, centered: id == focus, offset: offset)
    }

    private var earlierTitle: String? {
        guard runtime.hasEarlier else { return nil }
        if runtime.offline && !runtime.hasLocalHistory { return L10n.ui("更早的消息需要联网加载") }
        return loading ? L10n.ui("加载中…") : L10n.ui("加载更早消息")
    }

    private func cell(_ message: ChatMessage?, previous: ChatMessage?) -> any UIContentConfiguration {
        UIHostingConfiguration {
            Group {
                if let message {
                    timelineRow(message, previous: previous)
                        .id(message.liveKey)
                } else if runtime.offline && !runtime.hasLocalHistory {
                    Text(L10n.ui("更早的消息需要联网加载")).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Button(earlierTitle ?? L10n.ui("加载更早消息")) { earlier() }
                        .font(.footnote).disabled(loading).buttonStyle(.plain).foregroundStyle(.blue)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, previous == nil ? 12 : 0)
            .padding(.bottom, message == nil ? 6 : 0)
            .environment(runtime)
            .environment(pair)
            .environment(\.appFeedback, feedback)
            .environment(\.destinationAPI, runtime.destinationAPI)
            .environment(\.chatImageSession, session)
            .environment(\.chatImageRecording, recording)
            .environment(\.chatImageSharing, sharing)
            // Reusable cells forward taps to the visible timeline, never to the map behind it.
            .environment(\.recordingPhotoPreview, recording == nil ? nil : $recordingPhoto)
            .environment(\.captureChatImagePosition, ChatPreviewCapture(viewport: viewport))
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    private var latestPublished: Int64? {
        runtime.messages.last(where: { $0.publishSeq != "0" }).flatMap { Int64($0.publishSeq) }
    }

    var body: some View {
        ChatSurface(room: room, messages: runtime.transcript, pending: runtime.pending,
                    firstUnread: firstUnread, highlighted: highlighted, header: earlierTitle,
                    jump: jump, initial: start, target: target, previewing: session.viewingImage,
                    runtime: runtime, viewport: viewport, configuration: cell,
                    bottom: AnyView(bottom()
                        .environment(runtime)
                        .environment(\.appFeedback, feedback)
                        .environment(\.destinationAPI, runtime.destinationAPI)
                        .environment(\.chatImageSession, session)
                        .environment(\.chatImageRecording, recording)
                        .environment(\.chatImageSharing, sharing)),
                    bottomChanged: { atBottom = $0 },
                    saveAnchor: { id, offset in
                        runtime.saveAnchor(room: room.id, messageID: id, offset: Double(offset))
                    })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The dock ends at the keyboard guide. Paint the space below it outside its host.
            .background {
                Rectangle().fill(.bar)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .ignoresSafeArea(.container, edges: .bottom)
                    .allowsHitTesting(false)
            }
            .imagePreviewPresentation(item: $recordingPhoto, sourceView: { $0.zoomSource },
                                      onDismiss: { session.viewingImage = false }) { selection in
                ChatPhotoPreview(selection: selection)
                    .environment(runtime)
                    .environment(\.chatImageRecording, recording)
                    .environment(\.chatImageSharing, sharing)
            }
            .onDisappear { if !session.viewingImage { viewport.controller?.savePosition() } }
            .task {
                if let savedID, start == nil, session.focusMessage == nil,
                   NoticeHub.shared.focus?.target != room.id { context(savedID) }
            }
            .task(id: visible ? NoticeHub.shared.focus?.id : nil) {
                guard visible, let link = NoticeHub.shared.focus, link.target == room.id, !link.anchor.isEmpty else { return }
                let position = await runtime.locate(link.anchor, in: room.id, published: link.published)
                guard !Task.isCancelled, NoticeHub.shared.focus?.id == link.id, runtime.activeRoom?.id == room.id else { return }
                NoticeHub.shared.focus = nil
                switch position {
                case .timeline(let message): session.focusMessage = message
                case .archive: context(link.anchor)
                case .missing: feedback.info(runtime.offline ? L10n.ui("联网后可定位消息") : L10n.ui("暂时无法定位这条消息"), source: "chat.conversation")
                }
            }
            .task(id: visible ? session.focusMessage?.id : nil) {
                guard visible, let target = session.focusMessage, target.roomId == room.id else { return }
                session.focusMessage = nil
                guard let message = runtime.messages.first(where: { $0.liveKey == target.liveKey || $0.id == target.id }) else {
                    context(target.id)
                    return
                }
                highlighted = message.id
                self.target = ChatScrollRequest(key: message.liveKey, centered: true)
            }
            .task(id: highlighted) {
                guard highlighted != nil else { return }
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { highlighted = nil }
            }
            .task(id: atBottom && canMarkRead && NoticeHub.shared.focus?.target != room.id ? latestPublished : nil) {
                guard atBottom, canMarkRead, NoticeHub.shared.focus?.target != room.id, let visibleThrough = latestPublished else { return }
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, atBottom, runtime.activeRoom?.id == room.id else { return }
                    try await runtime.read(through: visibleThrough)
                } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.conversation") } }
            }
    }

    private func timelineRow(_ message: ChatMessage, previous: ChatMessage?) -> some View {
        let compact = previous.map { grouped($0, message) } ?? false
        return VStack(spacing: 0) {
            if let time = sectionTime(message, after: previous) {
                Text(time)
                    .font(.caption)
                    .foregroundStyle(ChatConversationPalette.muted)
                    .frame(minHeight: 17)
                    .padding(.top, previous == nil ? 0 : 16)
            }
            if message.id == firstUnread {
                HStack {
                    Rectangle().frame(height: 0.5)
                    Text(L10n.ui("以下是新消息")).font(.caption).fixedSize()
                    Rectangle().frame(height: 0.5)
                }.foregroundStyle(.blue).padding(.vertical, 10)
            }
            ChatBubble(room: room, message: message, grouped: compact,
                       inspect: inspect, reply: reply, report: report, context: context)
                .padding(.top, compact ? 4 : 12)
                .background(highlighted == message.id ? Color.accentColor.opacity(0.15) : Color.clear,
                            in: .rect(cornerRadius: 16))
        }
    }

    private func sectionTime(_ message: ChatMessage, after previous: ChatMessage?) -> String? {
        guard let date = ChatDate.parse(message.publishedAt) else { return nil }
        let calendar = Calendar.current
        if let previous, let last = ChatDate.parse(previous.publishedAt),
           calendar.isDate(last, inSameDayAs: date), date.timeIntervalSince(last) < 300 {
            return nil
        }
        let prefix: String
        if calendar.isDateInToday(date) { prefix = L10n.ui("今天") }
        else if calendar.isDateInYesterday(date) { prefix = L10n.ui("昨天") }
        else { prefix = date.formatted(date: .abbreviated, time: .omitted) }
        return prefix + String(format: " %02d:%02d", calendar.component(.hour, from: date),
                               calendar.component(.minute, from: date))
    }

    private func grouped(_ previous: ChatMessage, _ next: ChatMessage) -> Bool {
        guard previous.mine == next.mine,
              previous.mine || (previous.author != nil && previous.author?.id == next.author?.id),
              !["revoked", "withdrawn", "system"].contains(previous.kind),
              !["revoked", "withdrawn", "system"].contains(next.kind), (previous.identity ?? "unknown") == (next.identity ?? "unknown"),
              firstUnread != next.id, let a = ChatDate.parse(previous.publishedAt),
              let b = ChatDate.parse(next.publishedAt) else { return false }
        return Calendar.current.isDate(a, inSameDayAs: b) && abs(b.timeIntervalSince(a)) <= 120
    }

    private func earlier() {
        loading = true
        Task {
            defer { loading = false }
            do {
                try await runtime.loadEarlier()
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.conversation") } }
        }
    }
}

struct ChatRoomDetails: View {
    let room: ChatRoom
    let initial: HikingDestination?
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let showMap: () -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var destination: HikingDestination?
    @State private var team = TrailTeamSession()
    @State private var panel: TeamPanel?
    @State private var people: [ChatAvatar] = []
    @State private var serverOffset = 0.0
    @State private var busy = false
    @State private var failure: String?
    @State private var history = false
    @Environment(\.appFeedback) private var feedback
    @State private var route: HikingPublishedRoute?
    @State private var threadUpdate: ChatThread?
    @State private var available = true
    private var thread: ChatThread? {
        threadUpdate ?? runtime.threads.first { $0.id == room.id }
    }
    private var isPlace: Bool { room.type == "destination" }
    private var active: Bool { room.state == "open" && available }

    var body: some View {
        List {
            header.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let route, let shape = route.geometry, shape.hasValidReferenceGeometry, !isPlace && active {
                TeamRouteMap(lines: HikingCoordinates.project(shape.lines))
                    .id(route.versionId).frame(height: 182).allowsHitTesting(false)
                    .overlay(alignment: .topLeading) {
                        Label(route.title + " · " + RecordingRouteDistance.text(route.distanceM),
                              systemImage: "figure.hiking")
                            .font(.subheadline.bold()).lineLimit(2).padding(9)
                            .background(.regularMaterial, in: .capsule).padding(10)
                    }
                    .listRowInsets(EdgeInsets())
            }
            Section {
                if let place = destination ?? initial, isPlace {
                    NavigationLink {
                        HikingDestinationDetailView(api: runtime.destinationAPI, initial: place, selectRoute: selectRoute)
                    } label: { Label(L10n.ui("地点主页"), systemImage: "house") }
                }
                if !isPlace && active {
                    Button(L10n.ui("队伍群聊"), systemImage: "bubble.left.and.bubble.right") { dismiss() }
                }
                if active {
                    Button(isPlace ? L10n.ui("现场地图") : L10n.ui("队伍地图"), systemImage: "map") { showMap(); dismiss() }
                }
                Button(L10n.ui("查找聊天记录"), systemImage: "magnifyingglass") { history = true }
            }.foregroundStyle(.primary)
            if let failure {
                Button(failure + L10n.ui(" · 重新加载")) { Task { await load() } }
            }
            if active, let info = room.team {
                teamSection(info)
            }
            if active && isPlace && !people.isEmpty {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let members = people.filter {
                        (ChatDate.parse($0.expiresAt) ?? .distantPast) > timeline.date.addingTimeInterval(serverOffset)
                    }.map(\.author)
                    if !members.isEmpty {
                        VStack(alignment: .leading) {
                            Text(L10n.ui("现场徒友 {1}", "\(members.count)")).font(.headline)
                            portraits(members)
                        }
                    }
                }
            }
            if let thread, active {
                Section {
                    NavigationLink(L10n.ui("会话存储空间")) { ChatStoragePanel(room: room.id) }
                    Toggle(L10n.ui("置顶聊天"), isOn: Binding(get: { thread.pinned }, set: { update(.init(pinned: $0)) }))
                    NavigationLink { NoticeRoomPolicy(room:room) } label: {
                        LabeledContent(L10n.ui("会话提醒"),value:thread.muted ? L10n.ui("已限制") : L10n.ui("正常"))
                    }
                }.disabled(busy)
            }
        }
        .navigationTitle(isPlace ? L10n.ui("地点群详情") : L10n.ui("队伍详情"))
        .navigationBarTitleDisplayMode(.inline)
        .tint(HikingDiscoveryStyle.forest)
        .task(id: runtime.realtimeSuspended) {
            if runtime.realtimeSuspended { people = [] }
            else { await load() }
        }
        .task(id: team.team?.routeVersionId ?? room.team?.routeVersionId) {
            guard let id = team.team?.routeVersionId ?? room.team?.routeVersionId, active else { return }
            if route?.versionId == id { return }
            route = nil
            if let plan = team.team?.id ?? room.team?.planId, (team.team?.teamOnly ?? room.team?.teamOnly) == true {
                let value = try? await runtime.api.teamRoute(id, planID: plan)
                if !Task.isCancelled { route = value }
            } else if let value = await runtime.destinationAPI.routePreview(versionID: id),
               !Task.isCancelled, value.versionId == id, value.demo != true {
                route = value
            }
        }
        .task(id: panel) { if panel != nil { await team.run() } }
        .onChange(of: NoticeHub.shared.focus?.id) { _, id in
            if id != nil { history = false }
        }
        .sheet(isPresented: $history) { ChatArchive(room: room, anchor: nil) }
        .sheet(item: $panel, onDismiss: { Task { await load() } }) { page in
            TeamPanelView(panel: page, team: team, enter: { id in
                let info = try await team.fetch(planID: id)
                team.enter(info)
            }, focus: { _ in }, follow: { _ in }, recordingMode: false)
        }
    }

    @ViewBuilder private var header: some View {
        if isPlace {
            ZStack(alignment: .bottomLeading) {
                Color.green.opacity(0.3)
                cover
                LinearGradient(colors: [.clear, .black.opacity(0.76)], startPoint: .top, endPoint: .bottom)
                HStack {
                    VStack(alignment: .leading) {
                        Text(room.title).font(.title.bold())
                        if let summary = (destination ?? initial)?.summary {
                            Text(summary).font(.footnote).lineLimit(2)
                        }
                    }.foregroundStyle(.white)
                    Spacer()
                    if active {
                        let followed = thread?.followed == true
                        Button(followed ? L10n.ui("已关注") : L10n.ui("＋ 关注地点"), action: { update(.init(followed: !followed)) })
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(busy)
                    }
                }.padding()
            }.frame(minHeight: 208).clipped()
        } else {
            VStack(spacing: 8) {
                cover.frame(width: 104, height: 104).clipShape(Circle())
                Text(room.title).font(.title2.bold())
                if active, let details = team.team {
                    Text(L10n.ui("{1}/{2} 人", "\(details.members.count)", "\(details.maxPeople)")).foregroundStyle(.secondary)
                }
                if !active { Text(room.teamEnded == true ? L10n.ui("队伍已结束，仅可查看聊天记录") : L10n.ui("当前会话只读")).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity).padding()
        }
    }

    private var cover: some View {
        Color.clear.overlay {
            ZStack {
                Image("TrailSky").resizable().scaledToFill()
                AvatarPhoto(url: thread?.coverUrl)
            }
        }.clipped()
    }

    @ViewBuilder private func teamSection(_ info: ChatPlanInfo) -> some View {
        if let value = team.team {
            Section {
                if let title = value.routeTitle, value.routeVersionId != nil {
                    Button(title, systemImage: "point.topleft.down.to.point.bottomright.curvepath") { panel = .route }
                }
                if let day = value.day { LabeledContent(L10n.ui("出发日期"), value: day) }
                if let time = value.departure { LabeledContent(L10n.ui("出发时间"), value: String(time.prefix(5))) }
                if let meeting = value.meeting, !meeting.isEmpty { LabeledContent(L10n.ui("集合点"), value: meeting) }
            }
        }
        if !info.members.isEmpty {
            Section {
                NavigationLink {
                    ChatMemberDirectory(room: room, members: info.members, details: team.team, selectRoute: selectRoute)
                } label: { Text(L10n.ui("队伍成员 · {1}", "\(info.members.count)")) }
                portraits(info.members)
            }
        }
        if let value = team.team {
            Section {
                if value.isLeader {
                    Button(L10n.ui("邀请队友"), systemImage: "person.badge.plus") { panel = .invite }
                }
                Button(value.isLeader ? L10n.ui("队伍管理") : L10n.ui("队伍设置与退出"), systemImage: "gearshape") { panel = .details }
            } footer: {
                Text(L10n.ui("在记录页进入本队可开启队内位置共享，仅队员可见。"))
            }
        }
    }

    private func portraits(_ members: [ChatAuthor]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(members) { member in
                    NavigationLink {
                        ChatProfilePage(room: room, author: member, selectRoute: selectRoute)
                    } label: {
                        VStack {
                            ChatPortrait(name: member.name, url: member.avatarUrl, size: 50, look: member.avatarLook)
                            Text(member.name).font(.caption).lineLimit(1).frame(width: 54)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }.scrollIndicators(.hidden)
    }

    private func load() async {
        failure = nil
        do {
            if let id = room.destinationId {
                if initial == nil && destination == nil { destination = try await runtime.destinationAPI.destination(id) }
                if active && room.capabilities.contains("avatar") {
                    people = []
                    let service = LocationSharingService()
                    await service.monitorAvatars(api: runtime.api, roomID: room.id) { page in
                        guard let date = ChatDate.parse(page.serverTime) else { people = []; return }
                        serverOffset = date.timeIntervalSinceNow
                        people = page.items
                    } failed: { _ in people = [] }
                }
            } else if let info = room.team, room.state == "open" {
                team.bind(runtime, recording: false)
                let data = try await team.fetch(planID: info.planId)
                guard data.roomId == room.id else { throw ChatFailure.stale }
                try Task.checkCancellation()
                team.enter(data)
                available = true
            }
        } catch {
            if !Task.isCancelled {
                if room.team != nil { available = false; team.close() }
                failure = error.localizedDescription
            }
        }
    }

    private func update(_ body: ChatSetThreadBody) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                var change = body
                change.expectedRevision = thread?.revision
                threadUpdate = try await runtime.api.patch("rooms/\(room.id)/me/", body: change)
                try await runtime.refreshThreads()
                threadUpdate = nil
            } catch DestinationAPIError.http(409, _) {
                threadUpdate = nil
                try? await runtime.refreshThreads()
                feedback.warning(L10n.ui("会话设置已更新，请确认后重试。"), source: "chat.conversation")
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.conversation") } }
        }
    }
}

private struct ChatMemberDirectory: View {
    let room: ChatRoom
    let members: [ChatAuthor]
    let details: PlanLiveSnapshot?
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var query = ""
    var body: some View {
        List(members.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { member in
            NavigationLink {
                ChatProfilePage(room: room, author: member, selectRoute: selectRoute)
            } label: {
                HStack {
                    ChatPortrait(name: member.name, url: member.avatarUrl, size: 46, look: member.avatarLook)
                    Text(member.name)
                    if let info = details?.members.first(where: { $0.id == member.id }), info.role == "leader" {
                        Text(L10n.ui("队长")).font(.caption).foregroundStyle(.green).padding(5).background(.green.opacity(0.12), in: Capsule())
                    }
                    if details?.myId == member.id { Text(L10n.ui("我")).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle(L10n.ui("队伍成员"))
        .searchable(text: $query, prompt: L10n.ui("搜索成员"))
    }
}
