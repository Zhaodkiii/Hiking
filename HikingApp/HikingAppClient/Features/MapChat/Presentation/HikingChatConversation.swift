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

    func disappear(_ page: UUID, runtime: ChatRuntime, roomID: String) {
        visiblePages.remove(page)
        guard !managedByRecording, !viewingImage, visiblePages.isEmpty else { return }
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
    @State private var pendingDirect: ChatRoom?
    @State private var reloadAfterCard = false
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
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(item: $direct) { target in HikingChatConversation(roomID: target.id, outing: directTarget) }
        .onChange(of: direct?.id) { old, new in
            if old != nil && new == nil { directTarget = nil; attempt = UUID() }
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
        .onAppear { visible = true; session.appear(pageID) }
        .onDisappear { visible = false; session.disappear(pageID, runtime: runtime, roomID: roomID) }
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

            firstUnread = nil
            if let thread = runtime.threads.first(where: { $0.id == roomID }), thread.unread > 0 {
                firstUnread = runtime.messages.first {
                    (Int64($0.publishSeq) ?? 0) > (Int64(thread.lastReadSeq) ?? 0) && !$0.mine
                }?.id
            }
        } catch { failure = error.localizedDescription }
        loading = false
    }

    private func conversation(_ room: ChatRoom) -> some View {
        VStack(spacing: 0) {
            if map && room.type != "direct" {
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
                if let recording {
                    RecordingLiveChatStatus(recording: recording, sharing: sharing)
                } else if sharing.request != nil {
                    HikingLiveSharing(sharing: sharing).frame(maxWidth: 260).padding(.vertical, 4)
                }
                if !runtime.connected {
                    connectionWarning
                }
                if let peer = room.peer, let left = peer.remaining {
                    Button {
                        member = peer.author
                    } label: {
                        HStack {
                            Text("陌生人 · 还可发送 \(left) 条")
                            Spacer()
                            Text("加为好友").bold()
                        }.font(.subheadline).padding(10).background(.tint.opacity(0.09))
                    }
                }
                if room.type == "direct" {
                    OutingChatHeader(model: pair, focus: invitationID)
                }
                ChatTimelineView(room: room, firstUnread: firstUnread, focus: invitationID, session: session, visible: visible, jump: jump,
                                 canMarkRead: !session.viewingImage && phase == .active && (pushed || !showingOtherPage) &&
                                     member == nil && report == nil && history == nil,
                                 inspect: { member = $0 }, reply: { reply.wrappedValue = $0 }, report: { report = $0 },
                                 context: { history = .init(anchor: $0) })
                .environment(pair)
                .environment(\.chatImageRecording, recording)
                .environment(\.chatImageSharing, sharing)
                if room.type == "direct", room.chatAllowsSend, let target = pair.invitable {
                    VStack(spacing: 5) {
                        Text("发送即表示你同意组队").font(.caption).foregroundStyle(.secondary)
                        Button { pair.act("invite", id: target.id, revision: target.revision, runtime: runtime) } label: {
                            Label("邀请同行", systemImage: "person.2")
                        }.buttonStyle(OutingButton()).disabled(pair.busy)
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if room.chatAllowsSend {
                    ChatComposer(room: room, sharing: sharing, reply: reply, mention: $mention) { jump += 1 }
                } else {
                    VStack {
                        if let peer = room.peer, peer.remaining == 0, !room.capabilities.contains("muted") {
                            Button("已用完陌生人额度，申请加好友") { member = peer.author }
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
            guard room.type == "direct", phase == .active else { return }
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
            if !map || room.type == "direct" {
                ToolbarItem(placement: .principal) {
                    if pushed {
                        Text(room.title + (room.type == "destination" ? "现场群聊" : "队伍群聊"))
                            .font(.headline).lineLimit(1)
                    } else {
                        Button {
                            if room.type == "direct" { member = room.peer?.author }
                            else { switchPage() }
                        } label: {
                            VStack(spacing: 1) {
                                Text(room.title).font(.headline)
                                Text(subtitle(room)).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(room.type == "direct" ? "chat.profile" : "chat.toggleMap")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("更多", systemImage: "ellipsis") { moreActions(room) }
                }
            }
        }
        .sheet(item: $member, onDismiss: {
            // Wait for the sheet transition to finish before pushing the private conversation.
            defer { pendingDirect = nil; reloadAfterCard = false }
            guard runtime.activeRoom?.id == roomID else { return }
            if reloadAfterCard {
                reply.wrappedValue = nil
                runtime.close()
                loading = true
                attempt = UUID()
            } else if let target = pendingDirect, target.type == "direct", target.id != roomID {
                openDirect(target)
            }
        }) { author in
            ChatMemberCard(room: room, author: author, onDirect: { pendingDirect = $0 },
                           onBlocked: { reloadAfterCard = true })
        }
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
        Label("实时连接恢复中", systemImage: "wifi.exclamationmark")
            .font(.caption).foregroundStyle(ChatConversationPalette.muted)
            .padding(5).background(ChatConversationPalette.paper, in: .capsule)
    }

    @ViewBuilder private func moreActions(_ room: ChatRoom) -> some View {
        Button("聊天记录", systemImage: "clock") { history = .init(anchor: nil) }
        if let peer = room.peer {
            Button("查看资料", systemImage: "person") { member = peer.author }
        }
        if let team = room.team {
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
        if let team = room.team { return "队伍群聊 · \(team.members.count) 人" }
        if let peer = room.peer { return peer.relationship == "friend" ? "私聊 · 好友" : "私聊 · 陌生人" }
        return "地点群聊 · 进入地图"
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
                let _: ChatThread = try await runtime.api.patch("rooms/\(roomID)/me/", body: ChatSetThreadBody(followed: value))
                try await runtime.refreshThreads()
            } catch { notice = error.localizedDescription }
        }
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
    @State private var atBottom = false
    @State private var initial = true
    @State private var notice: String?
    @State private var loading = false
    @State private var unseen = 0
    @State private var highlighted: String?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var latestPublished: Int64? {
        runtime.messages.last(where: { $0.publishSeq != "0" }).flatMap { Int64($0.publishSeq) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if runtime.hasEarlier {
                        Button("加载更早消息") { earlier(proxy) }.disabled(loading)
                            .font(.footnote).padding(.bottom, 12)
                    }
                    let list = runtime.messages
                    ForEach(list.enumerated(), id: \.element.id) { index, message in
                        timelineRow(message, previous: index == 0 ? nil : list[index - 1])
                            .id(message.id)
                    }
                    Color.clear.frame(height: 2).id("latest")
                        .onScrollVisibilityChange(threshold: 0.5) { atBottom = $0 }
                }
                .padding(18)
            }
            .background(room.type == "destination" ? Color(uiColor: .systemBackground) : ChatConversationPalette.canvas)
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(atBottom ? .bottom : nil, for: .sizeChanges)
            .overlay {
                if runtime.messages.isEmpty {
                    ContentUnavailableView("暂无消息", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !atBottom && !runtime.messages.isEmpty {
                    Button {
                        proxy.scrollTo("latest", anchor: .bottom)
                    } label: {
                        Label(unseen > 0 ? "\(unseen) 条新消息" : "回到底部", systemImage: "arrow.down")
                    }.font(.caption.bold()).buttonStyle(.borderedProminent).padding()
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
                proxy.scrollTo(message.id, anchor: .center)
            }
            .task(id: highlighted) {
                guard highlighted != nil else { return }
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { withAnimation(reducedMotion ? nil : .easeOut) { highlighted = nil } }
            }
            .task {
                guard session.focusMessage?.roomId != room.id else { return }
                if initial, let focus, runtime.messages.contains(where: { $0.id == focus }) {
                    proxy.scrollTo(focus, anchor: .center)
                } else if initial, let firstUnread { proxy.scrollTo(firstUnread, anchor: .top) }
                initial = false
            }
            .onChange(of: jump) { proxy.scrollTo("latest", anchor: .bottom) }
            .onChange(of: latestPublished) { last, current in
                guard let current, current > (last ?? 0), !initial else { return }
                let sentPhoto = runtime.messages.contains {
                    $0.roomId == room.id && $0.mine && ($0.kind == "image" || $0.kind == "image_text")
                        && (Int64($0.publishSeq) ?? 0) > (last ?? 0)
                }
                if atBottom || sentPhoto { proxy.scrollTo("latest", anchor: .bottom) }
                else {
                    unseen += runtime.messages.count {
                        !$0.mine && (Int64($0.publishSeq) ?? 0) > (last ?? 0)
                    }
                }
            }
            .task(id: atBottom && canMarkRead ? latestPublished : nil) {
                guard atBottom, canMarkRead else { return }
                unseen = 0
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    guard runtime.activeRoom?.id == room.id else { return }
                    try await runtime.read()
                } catch { if !Task.isCancelled { notice = error.localizedDescription } }
            }
        }.chatNotice($notice)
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
                Text("以下为未读消息").font(.caption)
                    .foregroundStyle(ChatConversationPalette.muted)
                    .padding(.top, 10)
            }
            ChatBubble(room: room, message: message, grouped: compact,
                       inspect: inspect, reply: reply, report: report, context: context)
                .padding(.top, message.mine || compact ? 12 : 16)
                .background(highlighted == message.id ? Color.accentColor.opacity(0.15) : Color.clear,
                            in: .rect(cornerRadius: 16))
        }
    }

    private func sectionTime(_ message: ChatMessage, after previous: ChatMessage?) -> String? {
        guard let date = ChatDate.parse(message.publishedAt) else { return nil }
        let calendar = Calendar.current
        if let previous, let last = ChatDate.parse(previous.publishedAt),
           calendar.isDate(last, inSameDayAs: date), date.timeIntervalSince(last) <= 300 {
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
        guard previous.author?.id == next.author?.id, previous.identity == next.identity,
              firstUnread != next.id, let a = ChatDate.parse(previous.publishedAt),
              let b = ChatDate.parse(next.publishedAt) else { return false }
        return Calendar.current.isDate(a, inSameDayAs: b) && abs(b.timeIntervalSince(a)) < 180
    }

    private func earlier(_ proxy: ScrollViewProxy) {
        let anchor = runtime.messages.first?.id
        loading = true
        Task {
            defer { loading = false }
            do {
                try await runtime.loadEarlier()
                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
            } catch { notice = error.localizedDescription }
        }
    }
}
