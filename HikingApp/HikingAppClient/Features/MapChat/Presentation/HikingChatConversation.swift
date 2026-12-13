import SwiftUI

struct HikingChatConversation: View {
    let roomID: String
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    private let startsOnMap: Bool
    @State private var sharing = ChatPublicShare()
    @State private var map: Bool
    @State private var commentsHidden = false
    @State private var newComment = false
    @ScaledMetric(relativeTo: .subheadline) private var commentSize: CGFloat = 15
    @State private var loading = true
    @State private var failure: String?
    @State private var member: ChatAuthor?
    @State private var report: ChatMessage?
    @State private var reply: ChatMessage?
    @State private var mention: String?
    @State private var history: ChatArchiveTarget?
    @State private var direct: ChatRoom?
    @State private var pendingDirect: ChatRoom?
    @State private var reloadAfterCard = false
    @State private var notice: String?
    @State private var jump = 0
    @State private var firstUnread: String?
    @State private var attempt = UUID()

    init(roomID: String, startOnMap: Bool = false) {
        self.roomID = roomID
        startsOnMap = startOnMap
        _map = State(initialValue: startOnMap)
    }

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
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(item: $direct) { target in HikingChatConversation(roomID: target.id) }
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
        .onDisappear { if runtime.activeRoom?.id == roomID { runtime.close() } }
        .onChange(of: runtime.lastError) { _, value in
            if let value, runtime.activeRoom?.id == roomID {
                notice = value
                runtime.lastError = nil
            }
        }
        .chatNotice($notice)
    }

    private func load() async {
        loading = true
        failure = nil
        do {
            try await runtime.open(roomID: roomID)
            try Task.checkCancellation()
            guard let room = runtime.activeRoom, room.id == roomID else { throw ChatFailure.stale }
            if room.type == "direct" { map = false }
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
            if map {
                HikingChatMap(room: room, sharing: sharing, onMention: { mention = $0 }, onProfile: { member = $0 },
                              more: AnyView(moreActions(room)))
                    .overlay(alignment: .bottom) { comments(room) }
            } else {
                if sharing.request != nil {
                    PublicShareStopButton(sharing: sharing).padding(.vertical, 4)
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
                ChatTimelineView(room: room, firstUnread: firstUnread, jump: jump,
                                 canMarkRead: phase == .active && member == nil && report == nil && history == nil,
                                 inspect: { member = $0 }, reply: { reply = $0 }, report: { report = $0 },
                                 context: { history = .init(anchor: $0) })
            }
            if room.chatAllowsSend {
                ChatComposer(room: room, sharing: sharing, reply: $reply, mention: $mention) { jump += 1 }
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
        .task(id: sharing.request) {
            if let token = sharing.request { await sharing.run(token, room: room, runtime: runtime) }
        }
        .onChange(of: phase) { _, value in if value == .background { sharing.stop() } }
        .onChange(of: room.revision) { sharing.stop() }
        .onDisappear { sharing.stop() }
        .onChange(of: sharing.warning) { _, message in
            if let message { notice = message; sharing.warning = nil }
        }
        .navigationTitle(room.title)
        .navigationBarBackButtonHidden(startsOnMap && !map && room.type != "direct")
        .toolbar {
            if !map {
                if startsOnMap && room.type != "direct" {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回现场", systemImage: "chevron.left") { map = true }
                    }
                }
                ToolbarItem(placement: .principal) {
                    Button {
                        if room.type == "direct" { member = room.peer?.author }
                        else { map = true }
                    } label: {
                        VStack(spacing: 1) {
                            Text(room.title).font(.headline)
                            Text(subtitle(room)).font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(room.type == "direct" ? "chat.profile" : "chat.toggleMap")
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
                reply = nil
                attempt = UUID()
            } else if let target = pendingDirect, target.type == "direct", target.id != roomID {
                direct = target
            }
        }) { author in
            ChatMemberCard(room: room, author: author, onDirect: { pendingDirect = $0 },
                           onBlocked: { reloadAfterCard = true })
        }
        .sheet(item: $report) { ChatReportView(message: $0) }
        .sheet(item: $history) { ChatArchive(room: room, anchor: $0.anchor) }
        .onChange(of: runtime.messages) { _, messages in
            if let reply { self.reply = messages.first { $0.id == reply.id } }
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

    private func expandConversation() {
        map = false
        jump += 1
    }

    private func comments(_ room: ChatRoom) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if !runtime.connected { connectionWarning }
            if !commentsHidden {
                ForEach(runtime.messages.suffix(newComment ? 3 : 2)) { message in
                    comment(message, room: room)
                }
            }
            HStack {
                Button(action: expandConversation) {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold))
                        Text("展开群聊")
                    }
                    .contentShape(Rectangle().inset(by: -7))
                }
                .accessibilityIdentifier("chat.toggleMap")
                Spacer()
                Button {
                    commentsHidden.toggle()
                } label: {
                    Text(commentsHidden ? "显示弹幕" : "隐藏弹幕")
                        .contentShape(Rectangle().inset(by: -7))
                }
                .accessibilityIdentifier("chat.toggleComments")
            }
            .font(.subheadline)
            .frame(minHeight: 21)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 15)
        .padding(.top, 22)
        .padding(.bottom, 22)
        .background {
            LinearGradient(colors: [.clear, Color(red: 21/255, green: 53/255, blue: 36/255).opacity(0.62)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .onChange(of: runtime.messages.last?.id) { oldID, newID in
            if oldID != nil, newID != nil { newComment = true }
        }
    }

    private func comment(_ message: ChatMessage, room: ChatRoom) -> some View {
        let name = message.mine ? "我" : (message.author?.name ?? "用户")
        let label = room.type == "destination" && (!message.mine || message.hasKnownIdentity) ? name + " · " + message.statusLabel : name
        let color = message.identity == "offsite" ? Color(red: 201/255, green: 218/255, blue: 254/255)
                                                  : Color(red: 185/255, green: 241/255, blue: 191/255)
        return Button(action: expandConversation) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(label).font(.footnote.bold()).foregroundStyle(color)
                    .lineLimit(1).layoutPriority(1)
                Text(message.shortText).font(.system(size: commentSize))
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            .frame(minHeight: 20)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(red: 23/255, green: 53/255, blue: 40/255).opacity(0.85),
                        in: .rect(cornerRadius: 15))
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
            .background(ChatConversationPalette.canvas)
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
            .task {
                if initial, let firstUnread { proxy.scrollTo(firstUnread, anchor: .top) }
                initial = false
            }
            .onChange(of: jump) { proxy.scrollTo("latest", anchor: .bottom) }
            .onChange(of: latestPublished) { last, current in
                guard let current, current > (last ?? 0), !initial else { return }
                if atBottom { proxy.scrollTo("latest", anchor: .bottom) }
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
