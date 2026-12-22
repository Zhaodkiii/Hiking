import SwiftUI

struct HikingChatConversation: View {
    let roomID: String
    private let outing: OutingPerson?
    private let invitationID: String?
    private let startsOnMap: Bool
    private let destination: HikingDestination?
    private let routes: [HikingPublishedRoute]
    private let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var session = ConversationSession()
    @State private var showingOtherPage = false

    init(roomID: String, outing: OutingPerson? = nil, invitationID: String? = nil, startOnMap: Bool = false,
         destination: HikingDestination? = nil, routes: [HikingPublishedRoute] = [],
         selectRoute: ((HikingPublishedRoute) -> Void)? = nil) {
        self.roomID = roomID
        self.outing = outing
        self.invitationID = invitationID
        startsOnMap = startOnMap
        self.destination = destination
        self.routes = routes
        self.selectRoute = selectRoute
    }

    var body: some View {
        page(map: startsOnMap, pushed: false)
            .navigationDestination(isPresented: $showingOtherPage) {
                page(map: !startsOnMap, pushed: true)
            }
    }

    private func page(map: Bool, pushed: Bool) -> some View {
        ConversationPage(roomID: roomID, session: session, map: map, pushed: pushed,
                         destination: destination, routes: routes, selectRoute: selectRoute,
                         showingOtherPage: $showingOtherPage, outing: outing, invitationID: invitationID)
    }
}

/// Keep the socket and the public location lease alive across a native push/pop
/// between these two pages. An unrelated destination must release both.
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
        guard !managedByRecording, !viewingImage, visiblePages.isEmpty else { return }
        Task { @MainActor in
            await Task.yield()
            guard visiblePages.isEmpty else { return }
            sharing.stop()
            if !covered && runtime.activeRoom?.id == roomID { runtime.close() }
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
    @State private var requestedMap = false
    @State private var notice: String?
    @State private var jump = 0
    @State private var firstUnread: String?
    @State private var attempt = UUID()

    var body: some View {
        Group {
            if let room = runtime.activeRoom, room.id == roomID, !loading {
                conversation(room)
            } else if loading {
                ProgressView("正在打开会话")
            } else {
                ContentUnavailableView {
                    Label("无法打开会话", systemImage: "bubble.left")
                } description: {
                    Text(failure ?? runtime.lastError ?? "会话权限已更新，请重新加载。")
                } actions: {
                    Button("重新加载") { attempt = UUID() }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(mustConfirmExit)
        .toolbar {
            if mustConfirmExit {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回", systemImage: "chevron.backward") { confirmDiscard = true }
                }
            }
        }
        .confirmationDialog("放弃未发送图片？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃图片并继续", role: .destructive) {
                runtime.removeImage(in: roomID)
                if let pendingSwitch {
                    self.pendingSwitch = nil
                    openDirect(pendingSwitch)
                } else { dismiss() }
            }
            Button("取消", role: .cancel) { pendingSwitch = nil; directTarget = nil }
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
        .task(id: attempt) { await load() }
        .task(id: phase) {
            guard phase == .active else { return }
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
        }
        .onDisappear {
            visible = false
            if NoticeHub.shared.visibleRoom == roomID { NoticeHub.shared.visibleRoom = nil }
            session.disappear(pageID, runtime: runtime, roomID: roomID, covered: member != nil || details != nil)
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
                notice = value
                runtime.lastError = nil
            }
        }
        .chatNotice($notice)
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
        } catch { failure = runtime.offline ? "联网后可继续查看" : error.localizedDescription }
        loading = false
    }

    private func conversation(_ room: ChatRoom) -> some View {
        VStack(spacing: 0) {
            if map && room.type != "direct" && room.state == "open" {
                HikingChatMap(room: room, sharing: sharing, onMention: { mention = $0 }, onProfile: { member = $0 },
                              more: AnyView(moreActions(room)), destinationContext: destination,
                              routes: routes, selectRoute: selectRoute,
                              comments: AnyView(LiveMapComments(enabled: showDanmaku, composing: composing,
                                                               open: switchPage, session: session,
                                                               inspect: { member = $0 })),
                              chatBar: AnyView(mapBar(room)), composing: composing,
                              showingChat: session.viewingImage || (!pushed && showingOtherPage), showDanmaku: $showDanmaku)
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
                if !runtime.connected {
                    connectionWarning
                }
                if let peer = room.peer, let left = peer.remaining, left > 0, room.chatAllowsSend {
                    Text("对方回复前还可发送 \(left) 条消息")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        .padding(.vertical, 8).background(Color.blue.opacity(0.06))
                } else if room.peer?.chatMode == "reply_available" && room.chatAllowsSend {
                    Text("回复后，双方可继续聊天").font(.footnote).foregroundStyle(.secondary).padding(8)
                }
                if room.type == "direct" {
                    OutingChatHeader(model: pair, focus: invitationID)
                }
                ChatTimelineView(room: room, firstUnread: firstUnread.flatMap { runtime.unreadMarker(in: room.id, entry: $0) }, focus: invitationID, session: session, visible: visible, jump: jump,
                                 canMarkRead: visible && details == nil && !session.viewingImage && phase == .active && (pushed || !showingOtherPage) &&
                                     member == nil && report == nil && history == nil,
                                 inspect: { member = $0 }, reply: { reply.wrappedValue = $0 }, report: { report = $0 },
                                 context: { history = .init(anchor: $0) })
                .environment(pair)
                .environment(\.chatImageRecording, recording)
                .environment(\.chatImageSharing, sharing)
                if room.type == "direct", room.chatAllowsSend, room.peer?.canInvite != false, let target = pair.invitable {
                    VStack(spacing: 5) {
                        Text("发送即表示你同意两人同行").font(.caption).foregroundStyle(.secondary)
                        Button { pair.act("invite", id: target.id, revision: target.revision, runtime: runtime) } label: {
                            Label("邀请同行", systemImage: "person.2")
                        }.buttonStyle(OutingButton()).disabled(pair.busy)
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if room.chatAllowsSend {
                    ChatComposer(room: room, sharing: sharing, reply: reply, mention: $mention) { jump += 1 }
                } else {
                    VStack {
                        if let peer = room.peer, peer.chatMode == "waiting", !room.capabilities.contains("muted") {
                            Text("等待对方回复后可继续聊天")
                        } else {
                            Text(room.chatRestriction)
                        }
                    }
                    .font(.subheadline).frame(maxWidth: .infinity).padding()
                    .background(ChatConversationPalette.paper, ignoresSafeAreaEdges: .bottom)
                }
            }
        }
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
            if let message { notice = message; sharing.warning = nil }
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
                                ChatPortrait(name: peer.author.name, url: peer.author.avatarUrl, size: 32)
                            }
                            VStack(spacing: 1) {
                                Text(room.title).font(.headline)
                                Text(subtitle(room)).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                        }.frame(minHeight: 44)
                    }.buttonStyle(.plain)
                    .accessibilityHint(room.type == "direct" ? "查看个人主页" : "查看群详情")
                    .accessibilityIdentifier(room.type == "direct" ? "chat.profile" : "chat.details")
                }
                if room.type != "direct" && room.state == "open" {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("进入现场地图", systemImage: "map", action: switchPage)
                            .accessibilityIdentifier("chat.toggleMap")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("更多", systemImage: "ellipsis") { moreActions(room) }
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
        Label(runtime.offline ? "当前离线，仅显示本机已有消息" : "实时连接恢复中", systemImage: "wifi.exclamationmark")
            .font(.caption).foregroundStyle(ChatConversationPalette.muted)
            .padding(5).background(ChatConversationPalette.paper, in: .capsule)
    }

    @ViewBuilder private func moreActions(_ room: ChatRoom) -> some View {
        Button("聊天记录", systemImage: "clock") { history = .init(anchor: nil) }
        NavigationLink { NoticeRoomPolicy(room:room) } label: { Label("会话提醒",systemImage:"bell") }
        if let peer = room.peer {
            Button("查看个人主页", systemImage: "person") { member = peer.author }
        }
        if let team = room.team, room.teamEnded != true, !team.members.isEmpty {
            Menu("队员") {
                ForEach(team.members) { person in Button(person.name) { member = person } }
            }
        }
        if room.type == "destination" {
            let following = runtime.threads.first { $0.id == roomID }?.followed == true
            Button(following ? "取消关注" : "关注地点群") { follow(!following) }
        }
    }

    private func subtitle(_ room: ChatRoom) -> String {
        if room.teamEnded == true { return "队伍已结束 · 只读" }
        if let team = room.team { return "队伍群聊 · \(team.members.count) 人" }
        if let peer = room.peer { return peer.isMutual ? "互相关注" : peer.hasDialogue ? "私聊" : "陌生人" }
        return "地点群聊"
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
        if pushed { dismiss() }
        else { showingOtherPage = true }
    }

    @ViewBuilder private func mapBar(_ room: ChatRoom) -> some View {
        let controls = LiveMapChatControls(showDanmaku: $showDanmaku, composing: $composing,
                                           roomID: roomID, open: switchPage)
        if room.chatAllowsSend {
            ChatComposer(room: room, sharing: sharing, reply: reply, mention: $mention, mapControls: controls) {
                composing = false
            }
        } else {
            HStack {
                Text(room.chatRestriction)
                    .font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 10).background(.regularMaterial, in: Capsule())
                controls
            }
            .padding(.horizontal, 14).padding(.bottom, 4)
        }
    }

    private func follow(_ value: Bool) {
        Task {
            do {
                let _: ChatThread = try await runtime.api.patch("rooms/\(roomID)/me/", body: ChatSetThreadBody(
                    followed: value, expectedRevision: runtime.threads.first { $0.id == roomID }?.revision))
                try await runtime.refreshThreads()
            } catch DestinationAPIError.http(409, _) {
                try? await runtime.refreshThreads()
                notice = "关注状态已更新，请确认后重试。"
            } catch { notice = error.localizedDescription }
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

/// Geometry is sampled without publishing scroll events to the conversation.
@MainActor final class ChatTimelineViewport {
    var frames: [String: CGRect] = [:]
    var height: CGFloat = 0
    var restoring: (id: String, offset: CGFloat)?
    var previewAnchor: ChatPreviewAnchor?
}

struct ChatPreviewCapture {
    let viewport: ChatTimelineViewport
    let followsTail: Bool

    func callAsFunction(_ key: String) {
        viewport.previewAnchor = ChatPreviewAnchor(key: key, frame: viewport.frames[key], followsTail: followsTail)
    }
}

private struct ChatTimelineView: View {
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
    @Environment(ChatRuntime.self) private var runtime
    @State private var viewport = ChatTimelineViewport()
    @State private var tail = ChatTailPosition()
    private var atBottom: Bool { tail.atBottom }
    @State private var initial = true
    @State private var notice: String?
    @State private var loading = false
    @State private var unseen = ChatUnreadPosition()
    @State private var highlighted: String?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var latestPublished: Int64? {
        runtime.messages.last(where: { $0.publishSeq != "0" }).flatMap { Int64($0.publishSeq) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if runtime.hasEarlier && runtime.offline && !runtime.hasLocalHistory {
                        Text("更早的消息需要联网加载").font(.footnote).foregroundStyle(.secondary)
                    } else if runtime.hasEarlier {
                        Button("加载更早消息") { earlier(proxy) }.disabled(loading)
                            .font(.footnote).padding(.bottom, 12)
                    }
                    let list = runtime.messages
                    ForEach(list.enumerated(), id: \.element.liveKey) { index, message in
                        timelineRow(message, previous: index == 0 ? nil : list[index - 1])
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame in
                                viewport.frames[message.liveKey] = frame
                                if viewport.restoring?.id == message.liveKey { correctOffset(proxy) }
                            }
                            .onDisappear { viewport.frames.removeValue(forKey: message.liveKey) }
                            .id(message.liveKey)
                    }
                    Color.clear.frame(height: 14).id("latest")
                }
                .scrollTargetLayout()
                .padding(.horizontal, 14).padding(.top, 12)
            }
            .background(Color(uiColor: .systemBackground))
            .accessibilityIdentifier("chat.timeline")
            .environment(\.captureChatImagePosition, ChatPreviewCapture(
                viewport: viewport, followsTail: tail.following || atBottom
            ))
            .task(id: visible && !session.viewingImage) {
                guard visible, !session.viewingImage, viewport.previewAnchor != nil else { return }
                await Task.yield()
                guard !Task.isCancelled, let anchor = viewport.previewAnchor else { return }
                viewport.previewAnchor = nil
                guard runtime.activeRoom?.id == room.id, NoticeHub.shared.focus == nil,
                      session.focusMessage == nil else { return }
                if anchor.followsTail {
                    if !atBottom { followLatest(proxy) }
                } else if anchor.needsRestore(current: viewport.frames[anchor.key]),
                          runtime.messages.contains(where: { $0.liveKey == anchor.key }) {
                    tail.navigateToHistory()
                    viewport.restoring = (anchor.key, anchor.offset)
                    if viewport.frames[anchor.key] == nil { proxy.scrollTo(anchor.key, anchor: .top) }
                    else { correctOffset(proxy) }
                }
            }
            .onScrollGeometryChange(for: ChatTailPosition.Sample?.self) { geometry in
                let bounds = geometry.visibleRect
                guard bounds.height > 0, bounds.minY.isFinite, geometry.contentSize.height > 0 else { return nil }
                return .init(content: geometry.contentSize.height, viewport: bounds.height, offset: bounds.minY)
            } action: { old, current in
                guard let current else { return }
                if !initial, !session.viewingImage, current.movedIntoHistory(from: old) {
                    tail.navigateToHistory()
                }
                if tail.distance != current.distance { tail.measure(current.distance) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                viewport.height = height
                correctOffset(proxy)
            }
            .onScrollPhaseChange { _, phase in
                tail.gesture(phase == .interacting || phase == .decelerating)
                if phase == .interacting {
                    viewport.restoring = nil
                    viewport.previewAnchor = nil
                }
                if phase == .idle && visible && !initial { savePosition() }
            }
            .onDisappear { if !initial && !session.viewingImage { savePosition() } }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(tail.following ? .bottom : nil, for: .sizeChanges)
            .overlay {
                if runtime.messages.isEmpty {
                    ContentUnavailableView("暂无消息", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if tail.showsReturn && !runtime.messages.isEmpty {
                    Button {
                        if let first = unseen.first, runtime.messages.contains(where: { $0.id == first }) {
                            scrollToHistory(first, anchor: .top, proxy: proxy)
                            unseen = ChatUnreadPosition()
                        } else {
                            followLatest(proxy)
                        }
                    } label: {
                        Label(unseen.count > 0 ? "有 \(unseen.count) 条新消息" : "回到底部", systemImage: "arrow.down")
                    }.font(.caption.bold()).buttonStyle(.borderedProminent).padding()
                        .accessibilityIdentifier("chat.returnToBottom")
                }
            }
            .task(id: visible ? NoticeHub.shared.focus?.id : nil) {
                guard visible, let link = NoticeHub.shared.focus, link.target == room.id, !link.anchor.isEmpty else { return }
                let position = await runtime.locate(link.anchor, in: room.id, published: link.published)
                guard !Task.isCancelled, NoticeHub.shared.focus?.id == link.id, runtime.activeRoom?.id == room.id else { return }
                initial = false
                NoticeHub.shared.focus = nil
                switch position {
                case .timeline(let message): session.focusMessage = message
                case .archive: context(link.anchor)
                case .missing: notice = runtime.offline ? "联网后可定位消息" : "暂时无法定位这条消息"
                }
            }
            .task(id: visible ? session.focusMessage?.id : nil) {
                guard visible, let target = session.focusMessage, target.roomId == room.id else { return }
                initial = false
                session.focusMessage = nil
                guard let message = runtime.messages.first(where: { $0.liveKey == target.liveKey || $0.id == target.id }) else {
                    context(target.id)
                    return
                }
                highlighted = message.id
                scrollToHistory(message.id, anchor: .center, proxy: proxy)
            }
            .task(id: highlighted) {
                guard highlighted != nil else { return }
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { withAnimation(reducedMotion ? nil : .easeOut) { highlighted = nil } }
            }
            .task {
                guard session.focusMessage?.roomId != room.id,NoticeHub.shared.focus?.target != room.id else { return }
                if initial, let focus, runtime.messages.contains(where: { $0.id == focus }) {
                    scrollToHistory(focus, anchor: .center, proxy: proxy)
                } else if initial, let firstUnread, runtime.messages.contains(where: { $0.id == firstUnread }) {
                    scrollToHistory(firstUnread, anchor: .top, proxy: proxy)
                } else if initial && firstUnread == nil, let top = runtime.anchor(for: room.id) {
                    if let row = runtime.messages.first(where: { $0.id == top }) {
                        tail.navigateToHistory()
                        viewport.restoring = (row.liveKey, CGFloat(runtime.anchorOffset(for: room.id)))
                        proxy.scrollTo(row.liveKey, anchor: .top)
                        await Task.yield()
                        correctOffset(proxy)
                    } else {
                        context(top)
                    }
                }
                initial = false
            }
            .onChange(of: jump) {
                if !tail.following { followLatest(proxy) }
            }
            .onChange(of: runtime.messages.last?.liveKey) { _, key in
                // A top-aligned short thread has no bottom scroll offset to
                // preserve when it first overflows. Only an append changes
                // this key. Hydration and receipts keep the same identity.
                guard key != nil, !initial, tail.following, visible, !session.viewingImage,
                      viewport.restoring == nil, session.focusMessage == nil else { return }
                proxy.scrollTo("latest", anchor: .bottom)
            }
            .onChange(of: latestPublished) { last, current in
                guard let current, current > (last ?? 0), !initial, !tail.following else { return }
                for message in runtime.messages where !message.mine && (Int64(message.publishSeq) ?? 0) > (last ?? 0) {
                    unseen.append(message.id)
                }
            }
            .task(id: atBottom && canMarkRead && NoticeHub.shared.focus?.target != room.id ? latestPublished : nil) {
                guard atBottom, canMarkRead, NoticeHub.shared.focus?.target != room.id, let visibleThrough = latestPublished else { return }
                unseen = ChatUnreadPosition()
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, atBottom, runtime.activeRoom?.id == room.id else { return }
                    try await runtime.read(through: visibleThrough)
                } catch { if !Task.isCancelled { notice = error.localizedDescription } }
            }
        }.chatNotice($notice)
    }

    private func followLatest(_ proxy: ScrollViewProxy) {
        viewport.restoring = nil
        tail.follow()
        proxy.scrollTo("latest", anchor: .bottom)
    }

    private func scrollToHistory(_ id: String, anchor: UnitPoint, proxy: ScrollViewProxy) {
        guard let row = runtime.messages.first(where: { $0.id == id }) else { return }
        viewport.restoring = nil
        tail.navigateToHistory()
        proxy.scrollTo(row.liveKey, anchor: anchor)
    }

    private func correctOffset(_ proxy: ScrollViewProxy) {
        guard let target = viewport.restoring, let frame = viewport.frames[target.id], viewport.height > 0,
              frame.height > 0 else { return }
        viewport.restoring = nil
        let space = viewport.height - frame.height
        guard abs(space) > 1, target.offset.isFinite else { return }
        let fraction = max(-1, min(1, target.offset / space))
        proxy.scrollTo(target.id, anchor: UnitPoint(x: 0, y: fraction))
    }

    private func savePosition() {
        if tail.following || atBottom {
            runtime.saveAnchor(room: room.id, messageID: nil)
            return
        }
        let frames = viewport.frames.filter { $0.value.maxY > 0 && $0.value.minY < viewport.height }
        guard let row = frames.min(by: { abs($0.value.minY) < abs($1.value.minY) }) else { return }
        guard let message = runtime.messages.first(where: { $0.liveKey == row.key }) else { return }
        runtime.saveAnchor(room: room.id, messageID: message.id, offset: Double(row.value.minY))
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
                    Text("以下是新消息").font(.caption).fixedSize()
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
        if calendar.isDateInToday(date) { prefix = "今天" }
        else if calendar.isDateInYesterday(date) { prefix = "昨天" }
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

    private func earlier(_ proxy: ScrollViewProxy) {
        let anchor = runtime.messages.first?.id
        loading = true
        Task {
            defer { loading = false }
            do {
                try await runtime.loadEarlier()
                if let anchor { scrollToHistory(anchor, anchor: .top, proxy: proxy) }
            } catch { notice = error.localizedDescription }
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
    @State private var notice: String?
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
                    } label: { Label("地点主页", systemImage: "house") }
                }
                if !isPlace && active {
                    Button("队伍群聊", systemImage: "bubble.left.and.bubble.right") { dismiss() }
                }
                if active {
                    Button(isPlace ? "现场地图" : "队伍地图", systemImage: "map") { showMap(); dismiss() }
                }
                Button("查找聊天记录", systemImage: "magnifyingglass") { history = true }
            }.foregroundStyle(.primary)
            if let failure {
                Button(failure + " · 重新加载") { Task { await load() } }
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
                            Text("现场徒友 \(members.count)").font(.headline)
                            portraits(members)
                        }
                    }
                }
            }
            if let thread, active {
                Section {
                    NavigationLink("会话存储空间") { ChatStoragePanel(room: room.id) }
                    Toggle("置顶聊天", isOn: Binding(get: { thread.pinned }, set: { update(.init(pinned: $0)) }))
                    NavigationLink { NoticeRoomPolicy(room:room) } label: {
                        LabeledContent("会话提醒",value:thread.muted ? "已限制" : "正常")
                    }
                }.disabled(busy)
            }
        }
        .navigationTitle(isPlace ? "地点群详情" : "队伍详情")
        .navigationBarTitleDisplayMode(.inline)
        .tint(HikingDiscoveryStyle.forest)
        .task { await load() }
        .task(id: team.team?.routeVersionId ?? room.team?.routeVersionId) {
            guard let id = team.team?.routeVersionId ?? room.team?.routeVersionId, active else { return }
            if route?.versionId == id { return }
            route = nil
            if let value = try? await runtime.destinationAPI.routeVersion(id),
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
        .chatNotice($notice)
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
                        Button(followed ? "已关注" : "＋ 关注地点", action: { update(.init(followed: !followed)) })
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(busy)
                    }
                }.padding()
            }.frame(minHeight: 208).clipped()
        } else {
            VStack(spacing: 8) {
                cover.frame(width: 104, height: 104).clipShape(Circle())
                Text(room.title).font(.title2.bold())
                if active, let details = team.team {
                    Text("\(details.members.count)/\(details.maxPeople) 人").foregroundStyle(.secondary)
                }
                if !active { Text(room.teamEnded == true ? "队伍已结束，仅可查看聊天记录" : "当前会话只读").foregroundStyle(.secondary) }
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
                if let day = value.day { LabeledContent("出发日期", value: day) }
                if let time = value.departure { LabeledContent("出发时间", value: String(time.prefix(5))) }
                if let meeting = value.meeting, !meeting.isEmpty { LabeledContent("集合点", value: meeting) }
            }
        }
        if !info.members.isEmpty {
            Section {
                NavigationLink {
                    ChatMemberDirectory(room: room, members: info.members, details: team.team, selectRoute: selectRoute)
                } label: { Text("队伍成员 · \(info.members.count)") }
                portraits(info.members)
            }
        }
        if let value = team.team {
            Section {
                if value.isLeader {
                    Button("邀请队友", systemImage: "person.badge.plus") { panel = .invite }
                }
                Button(value.isLeader ? "队伍管理" : "队伍设置与退出", systemImage: "gearshape") { panel = .details }
            } footer: {
                Text("在记录页进入本队可开启队内位置共享，仅队员可见。")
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
                            ChatPortrait(name: member.name, url: member.avatarUrl, size: 50)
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
            } else if let info = room.team, info.teamKind == "trail" && room.state == "open" {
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
                notice = "会话设置已更新，请确认后重试。"
            } catch { notice = error.localizedDescription }
        }
    }
}

private struct ChatMemberDirectory: View {
    let room: ChatRoom
    let members: [ChatAuthor]
    let details: TrailTeam?
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var query = ""
    var body: some View {
        List(members.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { member in
            NavigationLink {
                ChatProfilePage(room: room, author: member, selectRoute: selectRoute)
            } label: {
                HStack {
                    ChatPortrait(name: member.name, url: member.avatarUrl, size: 46)
                    Text(member.name)
                    if let info = details?.members.first(where: { $0.id == member.id }), info.role == "leader" {
                        Text("队长").font(.caption).foregroundStyle(.green).padding(5).background(.green.opacity(0.12), in: Capsule())
                    }
                    if details?.myId == member.id { Text("我").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("队伍成员")
        .searchable(text: $query, prompt: "搜索成员")
    }
}
