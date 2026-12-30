import SwiftUI

struct ChatContacts: View {
    @Environment(ChatRuntime.self) private var runtime
    @State private var friends = ChatPages<ChatFriend>()
    @State private var query = ""
    @State private var selected: ChatRoom?
    @State private var opening = false
    @Environment(\.appFeedback) private var feedback

    var body: some View {
        List {
            NavigationLink { ChatMessageRequests() } label: {
                Label(L10n.ui("陌生人消息"), systemImage: "tray").badge(runtime.requestUnread)
            }
            NavigationLink { ChatPrivacySettings() } label: {
                Label(L10n.ui("隐私与举报"), systemImage: "hand.raised")
            }
            NavigationLink { ChatStoragePanel() } label: {
                Label(L10n.ui("存储空间"), systemImage: "internaldrive")
            }
            Section {
                if friends.items.isEmpty && !friends.loading && friends.errorMessage == nil {
                    Text(L10n.ui("互相关注后会自动成为好友")).foregroundStyle(.secondary)
                }
                ForEach(friends.items.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { person in
                    HStack {
                        NavigationLink { ChatProfilePage(contactID: person.id) } label: {
                            ChatPortrait(name: person.name, url: person.avatarUrl, look: person.avatarLook)
                            Text(person.name)
                        }
                        Button(L10n.ui("私聊"), systemImage: "message") {
                            opening = true
                            Task {
                                defer { opening = false }
                                do { selected = try await runtime.api.post("direct/", body: ChatDirectInput(contactId: person.id)) }
                                catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.contacts") } }
                            }
                        }.buttonStyle(.borderless).labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(opening)
                    }
                }
                ChatPageFooter(pages: friends) { await friends.load(runtime.api, "friends/", more: $0) }
            } header: { Text(L10n.ui("好友")) } footer: { Text(L10n.ui("取消关注后不再是好友，已经互相聊过仍可继续私聊。")) }
        }
        .navigationTitle(L10n.ui("联系人"))
        .navigationDestination(item: $selected) { HikingChatConversation(roomID: $0.id) }
        .searchable(text: $query, prompt: L10n.ui("搜索好友"))
        .task { await friends.load(runtime.api, "friends/") }
        .refreshable { await friends.load(runtime.api, "friends/") }
    }
}

struct ChatStoragePanel: View {
    var room: String?
    @Environment(ChatRuntime.self) private var runtime
    @State private var usage: ChatStorageUsage?
    @State private var selection: String?
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                if let usage {
                    category(L10n.ui("缩略图"), usage.thumbnails, "thumb")
                    category(L10n.ui("大图"), usage.pictures, "display")
                    LabeledContent(L10n.ui("待发送文件"), value: size(usage.pending))
                    Button(L10n.ui("清理全部缓存 · ") + size(usage.total), role: .destructive) { selection = "all" }
                        .disabled(usage.total == 0)
                }
                if working { ProgressView() }
                if let failure {
                    Button(failure + L10n.ui(" · 重试")) { Task { await update() } }
                }
            } footer: {
                Text(L10n.ui("不会删除聊天记录、草稿或待发送的文件。已清理的图片需要联网重新加载。"))
            }.disabled(working)
            if room == nil {
                Section(L10n.ui("按会话管理")) {
                    ForEach(runtime.threads) { thread in
                        NavigationLink(thread.title) { ChatStoragePanel(room: thread.id) }
                    }
                }
            }
        }
        .navigationTitle(room == nil ? L10n.ui("存储空间") : L10n.ui("会话存储空间"))
        .settingsSurface()
        .task { await update() }
        .confirmationDialog(L10n.ui("确认清理所选图片缓存？"), isPresented: Binding(
            get: { selection != nil }, set: { if !$0 { selection = nil } }
        ), titleVisibility: .visible, presenting: selection) { key in
            Button(L10n.ui("确认清理"), role: .destructive) { Task { await update(clear: key) } }
        }
    }
    private func size(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
    private func category(_ title: String, _ bytes: Int64, _ key: String) -> some View {
        Button { selection = key } label: {
            LabeledContent(title, value: size(bytes))
        }.disabled(bytes == 0).accessibilityHint(L10n.ui("清理") + title)
    }
    private func update(clear: String? = nil) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            if let clear { try await runtime.clearCache(room: room, variant: clear == "all" ? nil : clear) }
            usage = try await runtime.storageUsage(room: room)
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

/// Resolve the scoped identity inside the pushed destination. No contact data sheet.
struct ChatProfilePage: View {
    var room: ChatRoom?
    var sourceRoomID: String?
    private var authorRoomID: String? { sourceRoomID ?? room?.id }
    var author: ChatAuthor?
    var contactID: String?
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    var onBlocked: (() -> Void)?
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var target: ChatCard?
    @State private var selfProfile: MyHikingProfile?
    @State private var direct: ChatRoom?
    @State private var error: String?
    @Environment(\.appFeedback) private var feedback
    @State private var confirm: String?
    @State private var busy = false

    var body: some View {
        Group {
            if let selfProfile {
                ScrollView {
                    HikerHeader(profile: selfProfile.profile, counts: selfProfile) { EmptyView() }
                    if selfProfile.profile.isPublic {
                        NavigationLink(L10n.ui("查看公开主页")) {
                            HikingUserPage(api: runtime.destinationAPI, id: selfProfile.profile.publicId,
                                           selectRoute: selectRoute, preview: selfProfile.profile)
                        }
                    }
                }.ignoresSafeArea(edges: .top).navigationTitle(L10n.ui("我的主页"))
            } else if let target, target.profileState == "public", let id = target.publicId {
                HikingUserPage(api: runtime.destinationAPI, id: id, selectRoute: selectRoute,
                               startChat: target.actions.contains("direct") ? { startChat() } : nil,
                               relationChanged: { Task { try? await runtime.refreshThreads() } })
            } else if let error {
                ContentUnavailableView {
                    Label(L10n.ui("暂时无法查看主页"), systemImage: "person.crop.circle.badge.exclamationmark")
                } description: { Text(error) } actions: {
                    Button(L10n.ui("重新加载")) { Task { await resolve() } }
                }
            } else if let target {
                ContentUnavailableView {
                    Label(L10n.ui("主页暂不可见"), systemImage: "lock")
                } actions: {
                    if target.actions.contains("direct") { Button(L10n.ui("私聊")) { startChat() } }
                }
            } else { ProgressView(L10n.ui("正在打开主页")) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
            if let target, target.actions.contains("deny") || target.actions.contains("block") {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu(L10n.ui("更多"), systemImage: "ellipsis") {
                        if target.actions.contains("block"), authorRoomID != nil {
                            Button(L10n.ui("屏蔽此人的消息"), role: .destructive) { confirm = "block" }
                        }
                        if target.actions.contains("deny") {
                            Button(L10n.ui("拉黑此人"), role: .destructive) { confirm = "deny" }
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .confirmationDialog(confirm == "direct" ? L10n.ui("放弃未发送的图片并进入私聊？") : L10n.ui("可在联系人隐私设置中解除"),
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { action in
            Button(action == "direct" ? L10n.ui("放弃图片并继续") : action == "block" ? L10n.ui("确认屏蔽") : L10n.ui("确认拉黑"),
                   role: .destructive) { perform(action) }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .navigationDestination(item: $direct) { target in HikingChatConversation(roomID: target.id) }
        .task { await resolve() }
    }

    private func resolve() async {
        do {
            let card: ChatCard
            if let authorRoomID, let author {
                card = try await runtime.api.get("rooms/\(authorRoomID)/authors/\(author.id)/card/")
                if let resolved = card.author, resolved.id != author.id { throw ChatFailure.stale }
            } else if let contactID {
                card = try await runtime.api.get("contacts/\(contactID)/profile/")
            } else { throw ChatFailure.stale }
            try Task.checkCancellation()
            if card.profileState == "self" {
                let data: MyHikingProfile = try await runtime.destinationAPI.profileData("me/profile/")
                try Task.checkCancellation()
                selfProfile = data
            }
            target = card
            error = nil
        } catch {
            if !Task.isCancelled { target = nil; selfProfile = nil; self.error = error.localizedDescription }
        }
    }

    private func startChat() {
        if room?.type == "direct" { dismiss(); return }
        if let room, let image = runtime.imageDraft(for: room.id), image.phase != .sending {
            confirm = "direct"
        } else { perform("direct") }
    }

    private func perform(_ action: String) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let date = ChatDate.parse(target?.expiresAt), date.timeIntervalSinceNow < 10 { await resolve() }
                guard let target, target.actions.contains(action) else { throw ChatFailure.stale }
                let token = target.contactId == nil ? target.contactToken : nil
                if action == "direct" {
                    let result: ChatRoom = try await runtime.api.post("direct/",
                        body: ChatDirectInput(contactId: target.contactId, contactToken: token))
                    guard result.type == "direct" else { throw ChatFailure.protocolMismatch }
                    if let room { runtime.removeImage(in: room.id) }
                    direct = result
                } else {
                    if action == "block", let authorRoomID, let author {
                        let _: ChatRelation = try await runtime.api.post("me/blocks/",
                            body: ChatCreateBlocksBody(roomId: authorRoomID, publicAuthorId: author.id))
                    } else if action == "deny" {
                        let _: ChatRelation = try await runtime.api.post("me/denies/",
                            body: ChatCreateDeniesBody(contactId: target.contactId, contactToken: token))
                    } else { throw ChatFailure.stale }
                    onBlocked?()
                    dismiss()
                    try? await runtime.refreshThreads()
                }
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.contacts") } }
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
    @Environment(\.appFeedback) private var feedback
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Picker(L10n.ui("举报原因"), selection: $category) {
                    Text(L10n.ui("广告或垃圾消息")).tag("spam")
                    Text(L10n.ui("辱骂或骚扰")).tag("abuse")
                    Text(L10n.ui("侵犯隐私")).tag("privacy")
                    Text(L10n.ui("其他")).tag("other")
                }
                TextField(L10n.ui("补充说明（选填）"), text: $detail, axis: .vertical).lineLimit(3...8)
                Button(L10n.ui("提交举报")) {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let _: ChatCase = try await runtime.api.post("rooms/\(message.roomId)/messages/\(message.id)/reports/",
                                body: ChatReportBody(category: category, detail: detail.isEmpty ? nil : detail,
                                                     clientRequestId: requestID))
                            dismiss()
                        } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.contacts") } }
                    }
                }.disabled(busy)
                Text(L10n.ui("提交后可在联系人 → 隐私与举报中查看处理进展。")).font(.footnote)
            }
            .navigationTitle(L10n.ui("举报消息")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.ui("取消")) { dismiss() } }
        }
    }
}
