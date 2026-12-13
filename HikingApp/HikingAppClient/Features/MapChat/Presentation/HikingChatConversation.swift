import SwiftUI

struct HikingChatConversation: View {
    let roomID: String
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @State private var map: Bool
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
            if !runtime.connected {
                Label("实时连接恢复中", systemImage: "wifi.exclamationmark")
                    .font(.caption).foregroundStyle(.secondary).padding(4)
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
            if map {
                HikingChatMap(room: room, onMention: { mention = $0 }, onProfile: { member = $0 })
                    .overlay(alignment: .bottomLeading) { comments }
            } else {
                ChatTimelineView(room: room, firstUnread: firstUnread, jump: jump,
                             canMarkRead: phase == .active && member == nil && report == nil && history == nil,
                             inspect: { member = $0 }, reply: { reply = $0 }, report: { report = $0 },
                             context: { history = .init(anchor: $0) })
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if room.chatAllowsSend {
                ChatComposer(room: room, reply: $reply, mention: $mention) { jump += 1 }
            } else {
                VStack {
                    if let peer = room.peer, peer.remaining == 0, !room.capabilities.contains("muted") {
                        Button("已用完陌生人额度，申请加好友") { member = peer.author }
                    } else {
                        Text(room.chatRestriction)
                    }
                }.font(.subheadline).frame(maxWidth: .infinity).padding().background(.regularMaterial)
            }
        }
        .navigationTitle(room.title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(room.title).font(.headline).lineLimit(1)
                    Text(subtitle(room)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if room.type != "direct" {
                    Button { map.toggle() } label: {
                        Label(map ? "展开聊天" : "查看地图", systemImage: map ? "bubble.left.and.bubble.right" : "map")
                    }.accessibilityIdentifier("chat.toggleMap")
                }
                Menu {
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
                } label: { Label("更多", systemImage: "ellipsis") }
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

    private var comments: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(runtime.messages.suffix(3)) { message in
                Button { map = false; jump += 1 } label: {
                    Text((message.author?.name ?? "用户") + "  " + message.shortText)
                        .font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                        .foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.65), in: .rect(cornerRadius: 13))
                }
            }
        }.padding(.leading, 12).padding(.trailing, 58).padding(.bottom, 10)
    }

    private func subtitle(_ room: ChatRoom) -> String {
        if let team = room.team { return "队伍 · \(team.members.count) 人" }
        if let peer = room.peer { return peer.relationship == "friend" ? "好友" : "私聊" }
        return "地点群聊"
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
                LazyVStack(spacing: 10) {
                    if runtime.hasEarlier {
                        Button("加载更早消息") { earlier(proxy) }.disabled(loading)
                    }
                    let list = runtime.messages
                    ForEach(list.enumerated(), id: \.element.id) { index, message in
                        VStack {
                            if message.id == firstUnread {
                                Text("以下为未读消息").font(.caption).foregroundStyle(.secondary)
                            }
                            ChatBubble(room: room, message: message,
                                       grouped: index > 0 && grouped(list[index - 1], message),
                                       inspect: inspect, reply: reply, report: report, context: context)
                        }.id(message.id)
                    }
                    Color.clear.frame(height: 2).id("latest")
                        .onScrollVisibilityChange(threshold: 0.5) { atBottom = $0 }
                }.padding(.horizontal, 12).padding(.vertical, 8)
            }
            .background(Color(uiColor: .systemGroupedBackground))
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
