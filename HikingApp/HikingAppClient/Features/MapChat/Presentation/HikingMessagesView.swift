import SwiftUI

struct HikingMessagesView: View {
    @Environment(ChatRuntime.self) private var runtime
    let planning: HikingPlanningActions
    let signIn: () -> Void

    var body: some View {
        Group {
            if let api = planning.api, let account = api.accountID {
                if runtime.disabled {
                    List {
                        OutingInvitationLink()
                        NavigationLink("行程通知") {
                            HikingPlanNoticesView(api: api, onStart: planning.start, onSignIn: signIn)
                        }
                        ContentUnavailableView {
                            Label("聊天服务暂未开放", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        } description: {
                            Text("已暂停自动连接，服务恢复后可手动重试。")
                        } actions: {
                            Button("重新连接") { Task { await runtime.retryService() } }
                        }
                    }
                } else {
                    ChatInboxList {
                        HikingPlanNoticesView(api: api, onStart: planning.start, onSignIn: signIn)
                    }
                    .id(account)
                }
            } else {
                ContentUnavailableView {
                    Label("登录后查看消息", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("查看行程通知、同行申请和聊天消息。")
                } actions: {
                    Button("登录", action: signIn).buttonStyle(.borderedProminent)
                    NavigationLink("寻找地点聊天室") { ChatRoomDiscovery() }
                }
            }
        }
        .navigationTitle("消息")
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("messages.inbox")
    }
}

private struct ChatInboxList<Notices: View>: View {
    @ViewBuilder var notices: () -> Notices
    @Environment(ChatRuntime.self) private var runtime
    private enum Destination: Hashable { case contacts, discovery, requests }
    @State private var destination: Destination?
    @State private var category = "all"
    @State private var search = ""
    @State private var notice: String?
    @State private var requests = ChatPages<ChatThread>()
    @State private var invitations = ChatPages<ChatRequest>()
    @State private var refreshing = false
    @State private var refreshID = UUID()

    private var rows: [ChatThread] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return runtime.threads.filter { thread in
            guard thread.matches(category, search: "") else { return false }
            return query.isEmpty || thread.title.localizedStandardContains(query) ||
                thread.preview?.localizedStandardContains(query) == true ||
                runtime.draft(for: thread.id).localizedStandardContains(query)
        }
    }

    private var unreadRequests: Int { requests.items.reduce(0) { $0 + $1.unread } }
    private var hasInvitation: Bool { invitations.items.contains { $0.state == "pending" } }

    var body: some View {
        List {
            Picker("会话类型", selection: $category) {
                ForEach(["all", "destination", "team", "direct"], id: \.self) { value in
                    Text(InboxStyle.categoryTitle(value)).tag(value)
                        .accessibilityIdentifier("messages.category.\(value)")
                }
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            NavigationLink { notices() } label: {
                Label("行程通知", systemImage: "bell")
            }
            .accessibilityIdentifier("messages.planNotices")
            OutingInvitationLink()
            let conversations = rows
            if conversations.isEmpty {
                if refreshing {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView(search.isEmpty ? "暂无对话" : "未找到相关会话",
                                           systemImage: "bubble.left.and.bubble.right",
                                           description: Text("可从地点、行程或联系人开始聊天。"))
                }
            }
            ForEach(conversations) { thread in
                ChatThreadRow(thread: thread) { await refresh() }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh() }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索会话")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { contactsMenu }
        }
        .navigationDestination(item: $destination) { page in
            switch page {
            case .contacts: ChatContacts()
            case .discovery: ChatRoomDiscovery()
            case .requests: ChatMessageRequests()
            }
        }
        .task { await refresh(ifStale: true) }
        .onChange(of: runtime.updateRevision) {
            Task { await refresh(loadInbox: false) }
        }
        .chatNotice($notice)
    }

    private var contactsMenu: some View {
        Menu {
            Button { destination = .contacts } label: {
                Label(hasInvitation ? "联系人 · 新的好友申请" : "联系人", systemImage: "person.2")
            }
            Button { destination = .discovery } label: {
                Label("寻找地点聊天室", systemImage: "map")
            }
            Button { destination = .requests } label: {
                Label(unreadRequests == 0 ? "陌生人消息" : "陌生人消息（\(unreadRequests)）", systemImage: "tray")
            }
        } label: {
            Label("联系人与消息菜单", systemImage: hasInvitation || unreadRequests > 0 ? "person.badge.plus" : "person")
        }
        .accessibilityIdentifier("messages.contacts")
    }

    private func refresh(loadInbox: Bool = true, ifStale: Bool = false) async {
        let id = UUID()
        refreshID = id
        refreshing = true
        defer { if refreshID == id { refreshing = false } }
        if loadInbox {
            do { try await runtime.refreshThreads(ifStale: ifStale) }
            catch { if !Task.isCancelled, refreshID == id { notice = error.localizedDescription } }
        }
        // Count unread requests on all pages, and stop scanning invitations once
        // the first pending request is found. Never mix overlapping refreshes.
        var more = false
        repeat {
            guard !runtime.disabled, refreshID == id, !Task.isCancelled else { return }
            await requests.load(runtime.api, "inbox/", query: ["folder": "requests", "limit": "50"], more: more)
            more = true
        } while requests.cursor != nil && requests.errorMessage == nil
        more = false
        repeat {
            guard !runtime.disabled, refreshID == id, !Task.isCancelled else { return }
            await invitations.load(runtime.api, "friend-requests/",
                                   query: ["direction": "incoming", "limit": "50"], more: more)
            more = true
        } while invitations.cursor != nil && invitations.errorMessage == nil
            && !invitations.items.contains(where: { $0.state == "pending" })
    }
}

struct ChatMessageRequests: View {
    @Environment(ChatRuntime.self) private var runtime
    @State private var requests = ChatPages<ChatThread>()

    var body: some View {
        List {
            Section {
                ForEach(requests.items) { thread in
                    ChatThreadRow(thread: thread) { await refresh(false) }
                }
                ChatPageFooter(pages: requests, reload: refresh)
            } footer: {
                Text("陌生人图片默认折叠。加为好友前，每人最多发送 3 条消息。")
            }
        }
        .navigationTitle("陌生人消息")
        .overlay {
            if requests.items.isEmpty && !requests.loading && requests.errorMessage == nil {
                ContentUnavailableView("暂无陌生人消息", systemImage: "tray")
            }
        }
        .task { await refresh(false) }
        .refreshable { await refresh(false) }
    }

    private func refresh(_ more: Bool) async {
        await requests.load(runtime.api, "inbox/", query: ["folder": "requests"], more: more)
    }
}

private struct ChatThreadRow: View {
    let thread: ChatThread
    let reload: () async -> Void
    @Environment(ChatRuntime.self) private var runtime
    @State private var notice: String?

    var body: some View {
        let draft = runtime.draft(for: thread.id)
        NavigationLink { HikingChatConversation(roomID: thread.id) } label: {
            HStack(spacing: 14) {
                InboxPortrait(thread: thread)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(thread.title)
                            .font(.headline)
                            .lineLimit(1)
                        if thread.pinned { Image(systemName: "pin.fill").font(.caption) }
                        Spacer(minLength: 4)
                        Text(InboxStyle.timestamp(thread.latestAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    HStack(spacing: 8) {
                        Text(draft.isEmpty ? (thread.preview ?? "暂无消息") : "[草稿] " + draft)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if thread.muted { Image(systemName: "bell.slash").font(.caption) }
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .badge(thread.unread)
        .accessibilityIdentifier("messages.thread.\(thread.id)")
        .contextMenu {
            Button(thread.pinned ? "取消置顶" : "置顶") { change(.init(pinned: !thread.pinned)) }
            Button(thread.muted ? "恢复提醒" : "免打扰") { change(.init(muted: !thread.muted)) }
            if thread.type == "destination" {
                Button(thread.followed ? "取消关注" : "关注") { change(.init(followed: !thread.followed)) }
            }
            Button("移出列表", role: .destructive) { change(.init(hide: true)) }
        }
        .chatNotice($notice)
    }

    private func change(_ body: ChatSetThreadBody) {
        Task {
            do {
                let _: ChatThread = try await runtime.api.patch("rooms/\(thread.id)/me/", body: body)
                await reload()
            } catch { notice = error.localizedDescription }
        }
    }
}
