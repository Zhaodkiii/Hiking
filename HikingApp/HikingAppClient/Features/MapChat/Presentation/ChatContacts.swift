import SwiftUI

struct ChatContacts: View {
    @Environment(ChatRuntime.self) private var runtime
    @State private var friends = ChatPages<ChatFriend>()
    @State private var incoming = ChatPages<ChatRequest>()
    @State private var outgoing = ChatPages<ChatRequest>()
    @State private var selection: ChatRoom?
    @State private var removing: ChatFriend?
    @State private var notice: String?

    var body: some View {
        List {
            NavigationLink { ChatMessageRequests() } label: {
                Label("陌生人消息", systemImage: "tray")
            }
            NavigationLink { ChatPrivacySettings() } label: {
                Label("隐私与举报", systemImage: "hand.raised")
            }
            requests("收到的申请", "incoming", incoming)
            requests("发出的申请", "outgoing", outgoing)
            Section("好友") {
                if friends.items.isEmpty && !friends.loading {
                    Text("点击群聊头像即可申请加好友").foregroundStyle(.secondary)
                }
                ForEach(friends.items) { person in
                    Button {
                        Task {
                            do {
                                selection = try await runtime.api.post("direct/", body: ChatDirectInput(contactId: person.id))
                            } catch { notice = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            ChatPortrait(name: person.name, url: person.avatarUrl)
                            Text(person.name).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "bubble.left")
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("删除好友", role: .destructive) { removing = person }
                    }
                }
                ChatPageFooter(pages: friends) { await friends.load(runtime.api, "friends/", more: $0) }
            }
        }
        .navigationTitle("联系人")
        .navigationDestination(item: $selection) { room in HikingChatConversation(roomID: room.id) }
        .task { await load() }.refreshable { await load() }
        .confirmationDialog("删除好友后将恢复陌生人限制", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { friend in
            Button("删除「\(friend.name)」", role: .destructive) {
                Task {
                    do {
                        let _: ChatAck = try await runtime.api.delete("friends/\(friend.id)/")
                        await load()
                    } catch { notice = error.localizedDescription }
                }
            }
        }
        .chatNotice($notice)
    }

    @ViewBuilder
    private func requests(_ title: String, _ direction: String, _ pages: ChatPages<ChatRequest>) -> some View {
        Section(title) {
            ForEach(pages.items) { request in
                HStack {
                    Text(request.name)
                    Spacer()
                    if request.state == "pending" {
                        if direction == "incoming" {
                            Button("拒绝") { resolve(request, "reject") }.buttonStyle(.bordered)
                            Button("接受") { resolve(request, "accept") }.buttonStyle(.borderedProminent)
                        } else {
                            Button("撤销") { resolve(request, "cancel") }.buttonStyle(.bordered)
                        }
                    } else {
                        Text(["accepted": "已通过", "rejected": "已拒绝", "expired": "已过期",
                              "cancelled": "已撤销"][request.state] ?? "已处理")
                        .foregroundStyle(.secondary)
                    }
                }
            }
            ChatPageFooter(pages: pages) {
                await pages.load(runtime.api, "friend-requests/", query: ["direction": direction], more: $0)
            }
        }
    }

    private func resolve(_ request: ChatRequest, _ action: String) {
        Task {
            do {
                let _: ChatRequest = try await runtime.api.post("friend-requests/\(request.id)/resolve/",
                    body: ChatResolveFriendBody(action: action, expectedRevision: request.revision))
            } catch { notice = error.localizedDescription }
            await load()
        }
    }

    private func load() async {
        await friends.load(runtime.api, "friends/")
        await incoming.load(runtime.api, "friend-requests/", query: ["direction": "incoming"])
        await outgoing.load(runtime.api, "friend-requests/", query: ["direction": "outgoing"])
    }
}

struct ChatMemberCard: View {
    let room: ChatRoom
    let author: ChatAuthor
    let onDirect: (ChatRoom) -> Void
    let onBlocked: () -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var card: ChatCard?
    @State private var notice: String?
    @State private var confirming: String?
    @State private var busy = false
    @State private var requestID = UUID().uuidString

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    ChatPortrait(name: author.name, url: author.avatarUrl, size: 52)
                    Text(author.name).font(.headline)
                }
                if let card {
                    if room.type != "direct", card.actions.contains("direct") {
                        Button("发送私聊", systemImage: "bubble.left") { perform("direct", card) }
                    }
                    if card.actions.contains("request_friend") {
                        Button("申请加为好友", systemImage: "person.badge.plus") { perform("request_friend", card) }
                    }
                    if card.actions.contains("block") {
                        Button("屏蔽此人的消息", role: .destructive) { confirming = "block" }
                    }
                    if card.actions.contains("deny") {
                        Button("拉黑此人", role: .destructive) { confirming = "deny" }
                    }
                } else if loadFailed {
                    Button("重新加载资料", systemImage: "arrow.clockwise") { Task { await loadCard() } }
                } else { ProgressView() }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle("成员资料").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() }.disabled(busy) }
            .confirmationDialog("可在联系人隐私设置中解除", isPresented: Binding(
                get: { confirming != nil }, set: { if !$0 { confirming = nil } }
            ), titleVisibility: .visible, presenting: confirming) { action in
                Button(action == "block" ? "确认屏蔽" : "确认拉黑", role: .destructive) {
                    if let card { perform(action, card) }
                }
            }
            .task { await loadCard() }
            .chatNotice($notice)
        }.presentationDetents([.medium, .large])
    }

    @State private var loadFailed = false

    private func loadCard() async {
        loadFailed = false
        do {
            let response: ChatCard = try await runtime.api.get("rooms/\(room.id)/authors/\(author.id)/card/")
            guard response.author.id == author.id, runtime.activeRoom?.id == room.id else { throw ChatFailure.stale }
            card = response
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription; loadFailed = true }
        }
    }

    private func perform(_ action: String, _ card: ChatCard) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                switch action {
                case "direct":
                    let target: ChatRoom = try await runtime.api.post("direct/",
                        body: ChatDirectInput(contactToken: card.contactToken))
                    guard runtime.activeRoom?.id == room.id, target.type == "direct" else { throw ChatFailure.stale }
                    onDirect(target)
                    dismiss()
                case "request_friend":
                    let _: ChatRequest = try await runtime.api.post("friend-requests/",
                        body: ChatRequestFriendBody(contactToken: card.contactToken, clientRequestId: requestID))
                    notice = "已发送好友申请"
                    self.card?.actions.removeAll { $0 == action }
                default:
                    if action == "block" {
                        let _: ChatRelation = try await runtime.api.post("me/blocks/",
                            body: ChatCreateBlocksBody(roomId: room.id, publicAuthorId: author.id))
                    } else {
                        let _: ChatRelation = try await runtime.api.post("me/denies/",
                            body: ChatCreateDeniesBody(contactToken: card.contactToken))
                    }
                    onBlocked()
                    dismiss()
                }
            } catch { notice = error.localizedDescription }
        }
    }
}

struct ChatReportView: View {
    let message: ChatMessage
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var category = "spam"
    @State private var detail = ""
    @State private var requestID = UUID().uuidString
    @State private var notice: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("举报原因", selection: $category) {
                    Text("广告或垃圾消息").tag("spam")
                    Text("辱骂或骚扰").tag("abuse")
                    Text("侵犯隐私").tag("privacy")
                    Text("其他").tag("other")
                }
                TextField("补充说明（选填）", text: $detail, axis: .vertical).lineLimit(3...8)
                Button("提交举报") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let _: ChatCase = try await runtime.api.post("rooms/\(message.roomId)/messages/\(message.id)/reports/",
                                body: ChatReportBody(category: category, detail: detail.isEmpty ? nil : detail,
                                                     clientRequestId: requestID))
                            dismiss()
                        } catch { notice = error.localizedDescription }
                    }
                }.disabled(busy)
                Text("提交后可在联系人 → 隐私与举报中查看处理进展。").font(.footnote)
            }
            .navigationTitle("举报消息").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { dismiss() } }
            .chatNotice($notice)
        }
    }
}
