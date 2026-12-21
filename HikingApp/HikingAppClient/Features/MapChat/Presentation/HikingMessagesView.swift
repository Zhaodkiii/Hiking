import SwiftUI

enum ChatInboxDestination: Hashable { case contacts, discovery, requests, notices, outings }

@MainActor @Observable
final class ChatInboxControls {
    var search = ""
    var searching = false
    var category = "all"
}

struct ChatInboxToolbar: ToolbarContent {
    @Bindable var inbox: ChatInboxControls

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu("筛选", systemImage: inbox.category == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
                Picker("会话类型", selection: $inbox.category) {
                    ForEach(["all", "unread", "destination", "team", "direct"], id: \.self) { key in
                        Text(InboxStyle.categoryTitle(key)).tag(key).accessibilityIdentifier("messages.category.\(key)")
                    }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("搜索", systemImage: "magnifyingglass") { inbox.search = ""; inbox.searching = true }
        }
        ToolbarItem(placement: .topBarTrailing) { ChatInboxMenu() }
    }
}

struct ChatInboxMenu: View {
    @Environment(ChatRuntime.self) private var runtime
    private var count: Int { runtime.requestUnread }

    var body: some View {
        Menu {
            NavigationLink(value: ChatInboxDestination.contacts) { Label("联系人", systemImage: "person.2") }
            NavigationLink(value: ChatInboxDestination.discovery) { Label("寻找地点聊天室", systemImage: "map") }
            NavigationLink(value: ChatInboxDestination.requests) {
                Label(count == 0 ? "陌生人消息" : "陌生人消息（\(count)）", systemImage: "tray")
            }
            Divider()
            NavigationLink(value: ChatInboxDestination.notices) { Label("行程通知", systemImage: "bell") }
            NavigationLink(value: ChatInboxDestination.outings) { Label("同行邀请", systemImage: "person.2.fill") }
        } label: {
            Label("消息菜单", systemImage: "plus").overlay(alignment: .topTrailing) {
                if count > 0 { Circle().fill(.red).frame(width: 8, height: 8).offset(x: 4, y: -4) }
            }
        }
        .accessibilityValue(count > 0 ? "\(count) 条陌生人消息" : "")
        .accessibilityIdentifier("messages.contacts")
    }
}

struct HikingMessagesView: View {
    @Environment(ChatRuntime.self) private var runtime
    let controls: ChatInboxControls
    let planning: HikingPlanningActions
    let signIn: () -> Void

    var body: some View {
        Group {
            if let api = planning.api, let account = api.accountID {
                if runtime.disabled {
                    List {
                        NavigationLink("同行邀请") { OutingInboxView(api: api) }
                        NavigationLink("隐私与举报") { ChatPrivacySettings() }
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
                    ChatInboxList(controls: controls)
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
        .accessibilityIdentifier("messages.inbox")
    }
}


private struct InboxEntry: Identifiable {
    let id: String
    let timestamp: Date
    var thread: ChatThread?
    var service: ChatServiceItem?
}

private struct ChatInboxList: View {
    let controls: ChatInboxControls
    @Environment(ChatRuntime.self) private var runtime
    @State private var refreshing = false
    @State private var first = true
    @State private var failure: String?
    @State private var frozen: [String]?
    @State private var paging = false
    @State private var team = TrailTeamSession()
    @State private var showingTeams = false

    private var rows: [InboxEntry] {
        let query = controls.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if controls.searching && query.isEmpty { return [] }
        var result: [InboxEntry] = runtime.threads.compactMap { thread in
            guard thread.matches(controls.category, search: "") else { return nil }
            guard query.isEmpty || thread.title.localizedStandardContains(query) ||
                thread.preview?.localizedStandardContains(query) == true ||
                runtime.draft(for: thread.id).localizedStandardContains(query) else { return nil }
            return InboxEntry(id: thread.id, timestamp: ChatDate.parse(thread.latestAt) ?? .distantPast, thread: thread)
        }
        if !controls.searching && controls.category == "all" {
            for item in [runtime.services?.plan, runtime.services?.outing].compactMap({ $0 }) {
                result.append(InboxEntry(id: "service:" + item.kind, timestamp: ChatDate.parse(item.latestAt) ?? .distantPast, service: item))
            }
        }
        let rank = Dictionary(uniqueKeysWithValues: (frozen ?? []).enumerated().map { ($1, $0) })
        return result.sorted { a, b in
            if rank[a.id] != rank[b.id] { return (rank[a.id] ?? .max) < (rank[b.id] ?? .max) }
            let pinned = a.thread?.pinned == true
            if pinned != (b.thread?.pinned == true) { return pinned }
            return a.timestamp == b.timestamp ? a.id < b.id : a.timestamp > b.timestamp
        }
    }

    var body: some View {
        let entries = rows
        List {
            if runtime.offline {
                Label(controls.searching ? "仅搜索本机已加载会话" : "当前离线，仅显示本机已有消息", systemImage: "wifi.slash")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if controls.category != "all" {
                HStack {
                    Text(InboxStyle.categoryTitle(controls.category) + " · \(entries.count)").font(.subheadline.bold())
                    Spacer()
                    Button("清除筛选", systemImage: "xmark.circle.fill") { controls.category = "all" }.labelStyle(.iconOnly)
                }
            }
            if let failure {
                Button(failure + " · 重试") { Task { await refresh() } }
            } else if runtime.services?.unavailable.isEmpty == false && controls.category == "all" && !controls.searching {
                Button("部分通知暂不可用 · 重试") { Task { await refresh() } }
            }
            if entries.isEmpty && failure == nil {
                if controls.searching && controls.search.isEmpty {
                    Text("按会话名、最近消息或草稿搜索").foregroundStyle(.secondary)
                } else if first || refreshing {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView {
                        Label(controls.searching ? "未找到相关会话" : controls.category == "all" ? "暂无对话" :
                              "暂无\(InboxStyle.categoryTitle(controls.category))消息", systemImage: "bubble.left.and.bubble.right")
                    } actions: {
                        if controls.category == "direct" {
                            NavigationLink("联系人", value: ChatInboxDestination.contacts)
                        } else if controls.category == "team" {
                            Button("我的队伍") {
                                team.bind(runtime, recording: false)
                                showingTeams = true
                            }
                        } else if controls.category == "destination" || controls.category == "all" {
                            NavigationLink("寻找地点聊天室", value: ChatInboxDestination.discovery)
                        }
                    }
                }
            }
            ForEach(entries) { item in
                if let thread = item.thread {
                    ChatThreadRow(thread: thread) { await refresh() }
                } else if let service = item.service {
                    ServiceRow(item: service)
                }
            }
            if runtime.hasMoreThreads && (!runtime.offline || runtime.hasLocalThreads) {
                if paging { ProgressView() }
                else if !controls.searching || !controls.search.isEmpty {
                    Button(controls.searching ? "继续搜索更多会话" : "加载更多会话") { Task { await next() } }
                        .task { if !controls.searching && failure == nil && controls.category == "all" { await next() } }
                }
            }
        }
        .listStyle(.plain)
        .sheet(isPresented: $showingTeams, onDismiss: { team.close() }) {
            TeamPanelView(panel: .join, team: team, enter: { id in
                let value = try await team.fetch(planID: id)
                team.enter(value)
            }, focus: { _ in }, follow: { _ in }, recordingMode: false)
                .task { await team.run() }
        }
        .onScrollPhaseChange { _, phase in
            if phase == .idle { frozen = nil }
            else if frozen == nil { frozen = entries.map(\.id) }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh() }
        .task { await refresh(ifStale: true) }
    }

    private func next() async {
        guard !paging else { return }
        paging = true
        defer { paging = false }
        do { try await runtime.loadMoreThreads(); failure = nil }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    private func refresh(ifStale: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false; first = false }
        do { try await runtime.refreshThreads(ifStale: ifStale); failure = nil }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct ServiceRow: View {
    let item: ChatServiceItem
    private var plan: Bool { item.kind == "plan" }
    var body: some View {
        NavigationLink(value: plan ? ChatInboxDestination.notices : .outings) {
            HStack(spacing: 12) {
                Image(systemName: plan ? "bell.fill" : "person.2.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 50, height: 50).background((plan ? Color.blue : .orange).gradient, in: Circle())
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(item.title).font(.headline)
                        Spacer()
                        Text(InboxStyle.timestamp(item.latestAt)).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(item.preview).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        ChatUnreadCount(count: item.unread ?? item.pending ?? 0)
                    }
                }
            }.frame(minHeight: 58)
        }.accessibilityIdentifier(plan ? "messages.planNotices" : "messages.outings")
    }
}

private struct ChatUnreadCount: View {
    let count: Int
    var muted = false
    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : String(count)).font(.caption.bold()).foregroundStyle(.white)
                .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                .background(muted ? Color.gray : .red, in: .capsule).fixedSize()
                .accessibilityLabel("\(count) 条未读")
        }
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
                Text("陌生人图片默认折叠。对方回复前最多主动发送 3 条消息，回复后可持续聊天。")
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirm = false
    @State private var busy = false
    let thread: ChatThread
    let reload: () async -> Void
    @Environment(ChatRuntime.self) private var runtime
    @State private var notice: String?

    var body: some View {
        let draft = runtime.draft(for: thread.id)
        NavigationLink { HikingChatConversation(roomID: thread.id) } label: {
            HStack(spacing: 12) {
                InboxPortrait(thread: thread)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(thread.title)
                            .font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        if thread.pinned { Image(systemName: "pin.fill").font(.caption).accessibilityLabel("已置顶") }
                        Spacer(minLength: 4)
                        Text(InboxStyle.timestamp(thread.latestAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    HStack(spacing: 8) {
                        Group {
                            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(thread.preview ?? "暂无消息")
                            } else {
                                Text("\(Text("[草稿]").foregroundStyle(.red)) \(draft)")
                            }
                        }.font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        Spacer(minLength: 4)
                        if thread.muted { Image(systemName: "bell.slash").font(.caption).accessibilityLabel("免打扰") }
                        ChatUnreadCount(count: thread.unread, muted: thread.muted)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .disabled(busy)
        .listRowBackground(thread.pinned ? Color(uiColor: .secondarySystemBackground) : Color(uiColor: .systemBackground))
        .swipeActions(allowsFullSwipe: false) {
            Button("移出列表", role: .destructive) { confirm = true }
            Button(thread.muted ? "恢复提醒" : "免打扰") { change(.init(muted: !thread.muted)) }.tint(.orange)
        }
        .confirmationDialog("从我的列表移出「\(thread.title)」？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认移出", role: .destructive) { change(.init(hide: true)) }
        } message: {
            Text("保留聊天记录和草稿。收到新消息后会重新出现。")
        }
        .accessibilityIdentifier("messages.thread.\(thread.id)")
        .accessibilityAction(named: Text(thread.pinned ? "取消置顶" : "置顶")) {
            change(.init(pinned: !thread.pinned))
        }
        .accessibilityAction(named: Text(thread.muted ? "恢复提醒" : "免打扰")) {
            change(.init(muted: !thread.muted))
        }
        .accessibilityAction(named: "移出列表") { confirm = true }
        .contextMenu {
            Button(thread.pinned ? "取消置顶" : "置顶") { change(.init(pinned: !thread.pinned)) }
            Button(thread.muted ? "恢复提醒" : "免打扰") { change(.init(muted: !thread.muted)) }
            if thread.type == "destination" {
                Button(thread.followed ? "取消关注" : "关注") { change(.init(followed: !thread.followed)) }
            }
            Button("移出列表", role: .destructive) { confirm = true }
        }
        .chatNotice($notice)
    }

    private func change(_ body: ChatSetThreadBody) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                var change = body
                change.expectedRevision = thread.revision
                let _: ChatThread = try await runtime.api.patch("rooms/\(thread.id)/me/", body: change)
                await reload()
            } catch DestinationAPIError.http(409, _) {
                await reload()
                notice = "会话设置已更新，请确认后重试。"
            } catch { notice = error.localizedDescription }
        }
    }
}
