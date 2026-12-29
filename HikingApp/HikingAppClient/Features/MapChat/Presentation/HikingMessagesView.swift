import SwiftUI

enum ChatInboxDestination: Hashable { case contacts, discovery, requests, notices, outings, center }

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
            Menu(L10n.ui("筛选"), systemImage: inbox.category == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
                Picker(L10n.ui("会话类型"), selection: $inbox.category) {
                    ForEach(["all", "unread", "destination", "team", "direct"], id: \.self) { key in
                        Text(InboxStyle.categoryTitle(key)).tag(key).accessibilityIdentifier("messages.category.\(key)")
                    }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(L10n.ui("搜索"), systemImage: "magnifyingglass") { inbox.search = ""; inbox.searching = true }
        }
        ToolbarItem(placement: .topBarTrailing) { ChatInboxMenu() }
    }
}

struct ChatInboxMenu: View {
    @Environment(ChatRuntime.self) private var runtime
    private var count: Int { runtime.requestUnread }

    var body: some View {
        Menu {
            NavigationLink(value: ChatInboxDestination.contacts) { Label(L10n.ui("联系人"), systemImage: "person.2") }
            NavigationLink(value: ChatInboxDestination.discovery) { Label(L10n.ui("寻找地点聊天室"), systemImage: "map") }
            NavigationLink(value: ChatInboxDestination.requests) {
                Label(count == 0 ? L10n.ui("陌生人消息") : L10n.ui("陌生人消息（{1}）", "\(count)"), systemImage: "tray")
            }
            Divider()
            NavigationLink(value: ChatInboxDestination.center) { Label(L10n.ui("通知中心"), systemImage:"bell.badge") }
            NavigationLink(value: ChatInboxDestination.notices) { Label(L10n.ui("行程通知"), systemImage: "bell") }
            NavigationLink(value: ChatInboxDestination.outings) { Label(L10n.ui("同行邀请"), systemImage: "person.2.fill") }
        } label: {
            Label(L10n.ui("消息菜单"), systemImage: "plus").overlay(alignment: .topTrailing) {
                if count > 0 { Circle().fill(.red).frame(width: 8, height: 8).offset(x: 4, y: -4) }
            }
        }
        .accessibilityValue(count > 0 ? L10n.ui("{1} 条陌生人消息", "\(count)") : "")
        .accessibilityIdentifier("messages.contacts")
    }
}

struct HikingMessagesView: View {
    @Environment(ChatRuntime.self) private var runtime
    let controls: ChatInboxControls
    let planning: HikingPlanningActions
    let signIn: () -> Void
    var validating = false

    var body: some View {
        Group {
            if let api = planning.api, let account = api.accountID {
                if runtime.disabled {
                    List {
                        NavigationLink(L10n.ui("通知中心")) { NoticeCenterView() }
                        NavigationLink(L10n.ui("同行邀请")) { OutingInboxView(api: api) }
                        NavigationLink(L10n.ui("隐私与举报")) { ChatPrivacySettings() }
                        NavigationLink(L10n.ui("行程通知")) {
                            HikingPlanNoticesView(api: api, onStart: planning.start, onSignIn: signIn)
                        }
                        ContentUnavailableView {
                            Label(L10n.ui("聊天服务暂未开放"), systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        } description: {
                            Text(L10n.ui("已暂停自动连接，服务恢复后可手动重试。"))
                        } actions: {
                            Button(L10n.ui("重新连接")) { Task { await runtime.retryService() } }
                        }
                    }
                } else {
                    ChatInboxList(controls: controls, validating: validating)
                        .id(account)
                }
            } else {
                ContentUnavailableView {
                    Label(L10n.ui("登录后查看消息"), systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text(L10n.ui("查看行程通知、同行申请和聊天消息。"))
                } actions: {
                    Button(L10n.ui("登录"), action: signIn).buttonStyle(.borderedProminent)
                    NavigationLink(L10n.ui("寻找地点聊天室")) { ChatRoomDiscovery() }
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

struct ChatInboxList: View {
    let controls: ChatInboxControls
    var validating = false
    @Environment(ChatRuntime.self) private var runtime
    @State private var refreshing = false
    @State private var first = true
    @State private var failure: String?
    @State private var frozen: [String]?
    @State private var paging = false
    @Environment(\.hikingPlanningActions) private var planning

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
            if let service = NoticeHub.shared.current, service.account == runtime.destinationAPI.accountID {
                let unread = max(0, service.counters["service_unread"].integer - (runtime.services?.plan?.unread ?? 0))
                let latest = service.notices.first { !$0.scene.hasPrefix("plan.") && !$0.scene.hasPrefix("outing.") }
                if unread > 0 || latest != nil {
                    let stamp = latest?.date ?? service.verified ?? Date()
                    result.append(InboxEntry(id:"service:center",timestamp:stamp,service:
                        ChatServiceItem(kind:"center",title:L10n.ui("通知中心"),preview:latest?.summary ?? L10n.ui("查看服务通知"),
                                        latestAt:stamp.ISO8601Format(),unread:unread)))
                }
            }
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
            if !entries.isEmpty, let issue {
                Button(issue + L10n.ui(" · 重试")) { Task { await refresh() } }
                    .disabled(refreshing)
            }
            ForEach(entries) { item in
                if let thread = item.thread {
                    ChatThreadRow(thread: thread) { await refresh() }
                } else if let service = item.service {
                    ServiceRow(item: service)
                }
            }
            if !entries.isEmpty && canPage {
                if paging { ProgressView() }
                else if !controls.searching || !controls.search.isEmpty {
                    Button(controls.searching ? L10n.ui("继续搜索更多会话") : L10n.ui("加载更多会话")) { Task { await next() } }
                        .task { if !controls.searching && failure == nil && controls.category == "all" { await next() } }
                }
            }
        }
        .listStyle(.plain)
        .onScrollPhaseChange { _, phase in
            if phase == .idle { frozen = nil }
            else if frozen == nil { frozen = entries.map(\.id) }
        }
        .overlay {
            if entries.isEmpty { emptyState }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let service = NoticeHub.shared.current, let failure = service.failedAction {
                    NoticeActionProblem(service:service,failure:failure)
                }
                if let service = NoticeHub.shared.current, service.failed && !runtime.offline {
                    Button(L10n.ui("部分通知暂不可用 · 重试")) { Task { await service.refresh(force:true) } }
                        .font(.footnote).frame(minHeight:44)
                }
                if runtime.offline && !validating && !entries.isEmpty {
                    Label(controls.searching ? L10n.ui("仅搜索本机已加载会话") : L10n.ui("当前离线，仅显示本机已有消息"), systemImage: "wifi.slash")
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
                }
                if controls.category != "all" {
                    HStack {
                        Text(InboxStyle.categoryTitle(controls.category) + " · \(entries.count)").font(.subheadline.bold())
                        Spacer()
                        Button(L10n.ui("清除筛选"), systemImage: "xmark.circle.fill") { controls.category = "all" }.labelStyle(.iconOnly)
                    }.frame(minHeight: 44)
                }
            }
            .padding(.horizontal)
            .background(.background)
        }
        .preference(key: PageOfflineStatus.self, value: runtime.offline && !validating)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh(); await NoticeHub.shared.current?.refresh(force:true) }
        .task { await refresh(ifStale: true) }
    }

    private var canPage: Bool {
        runtime.hasMoreThreads && (!runtime.offline || runtime.hasLocalThreads)
    }

    private var issue: String? {
        if let failure { return failure }
        if runtime.offline { return nil }
        if runtime.inboxNeedsRepair { return L10n.ui("部分会话尚未同步") }
        if runtime.services?.unavailable.isEmpty == false && controls.category == "all" && !controls.searching {
            return L10n.ui("部分通知暂不可用")
        }
        return nil
    }

    @ViewBuilder private var emptyState: some View {
        if controls.searching && controls.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView(L10n.ui("搜索会话"), systemImage: "magnifyingglass",
                                   description: Text(L10n.ui("按会话名、最近消息或草稿搜索")))
        } else if first || refreshing || paging || validating && !controls.searching && controls.category == "all" {
            ProgressView(runtime.inboxNeedsRepair ? L10n.ui("正在核对会话…") : L10n.ui("正在加载消息…"))
        } else if let issue, !runtime.offline {
            ContentUnavailableView {
                Label(L10n.ui("消息暂未同步"), systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text(issue)
            } actions: {
                Button(L10n.ui("重新同步")) { Task { await refresh() } }.buttonStyle(.borderedProminent)
            }
        } else if canPage {
            ContentUnavailableView {
                Label(L10n.ui("还有会话未加载"), systemImage: "text.bubble")
            } actions: {
                Button(controls.searching ? L10n.ui("继续搜索") : L10n.ui("加载更多会话")) { Task { await next() } }
                    .task { if !controls.searching && controls.category == "all" { await next() } }
            }
        } else if runtime.offline {
            ContentUnavailableView {
                Label(L10n.ui("当前离线"), systemImage: "wifi.slash")
            } description: {
                Text(controls.searching ? L10n.ui("本机没有匹配的会话，联网后可继续搜索。") : L10n.ui("暂无可离线查看的会话，联网后将自动同步。"))
            }
        } else if controls.searching {
            ContentUnavailableView {
                Label(L10n.ui("未找到相关会话"), systemImage: "magnifyingglass")
            } actions: {
                Button(L10n.ui("清除搜索")) { controls.search = "" }
            }
        } else if controls.category == "all" {
            ContentUnavailableView {
                VStack(spacing: 16) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 56, weight: .regular)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(L10n.ui("还没有消息")).font(.title3.weight(.semibold))
                }
            } description: {
                Text(L10n.ui("和徒友聊聊路线，或加入感兴趣的地点聊天室。"))
                    .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: 260)
            } actions: {
                VStack(spacing: 8) {
                    NavigationLink(value: ChatInboxDestination.discovery) {
                        Text(L10n.ui("发现地点聊天室")).font(.headline).padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    NavigationLink(value: ChatInboxDestination.contacts) {
                        Text(L10n.ui("查看联系人")).frame(minHeight: 44)
                    }.buttonStyle(.plain).foregroundStyle(.tint)
                }
            }
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("messages.empty")
        } else {
            ContentUnavailableView {
                Label(controls.category == "unread" ? L10n.ui("暂无未读消息") : L10n.ui("暂无") + InboxStyle.categoryTitle(controls.category) + L10n.ui("会话"),
                      systemImage: "bubble.left.and.bubble.right")
            } actions: {
                switch controls.category {
                case "direct": NavigationLink(L10n.ui("查看联系人"), value: ChatInboxDestination.contacts)
                case "team":
                    NavigationLink(L10n.ui("我的计划")) {
                        HikingMyPlansView(api: runtime.destinationAPI, onStart: planning.start, onSignIn: planning.signIn)
                    }
                case "destination": NavigationLink(L10n.ui("发现地点聊天室"), value: ChatInboxDestination.discovery)
                default: Button(L10n.ui("查看全部会话")) { controls.category = "all" }
                }
            }
        }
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
        do {
            if ifStale { try await runtime.refreshThreads(ifStale: true) }
            else { try await runtime.retryInbox() }
            try? await runtime.syncPrivateChanges(epoch: runtime.generation)
            failure = nil
        }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct ServiceRow: View {
    let item: ChatServiceItem
    private var plan: Bool { item.kind == "plan" }
    var body: some View {
        NavigationLink(value: item.kind == "center" ? ChatInboxDestination.center : plan ? .notices : .outings) {
            HStack(spacing: 12) {
                Image(systemName: item.kind == "center" ? "bell.badge.fill" : plan ? "calendar" : "person.2.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 50, height: 50).background((item.kind == "center" ? Color.teal : plan ? Color.blue : .orange).gradient, in: Circle())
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
        }.accessibilityIdentifier(item.kind == "center" ? "messages.center" : plan ? "messages.planNotices" : "messages.outings")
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
                .accessibilityLabel(L10n.ui("{1} 条未读", "\(count)"))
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
                Text(L10n.ui("陌生人图片默认折叠。对方回复前最多主动发送 3 条消息，回复后可持续聊天。"))
            }
        }
        .navigationTitle(L10n.ui("陌生人消息"))
        .overlay {
            if requests.items.isEmpty && !requests.loading && requests.errorMessage == nil {
                ContentUnavailableView(L10n.ui("暂无陌生人消息"), systemImage: "tray")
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
    @Environment(\.appFeedback) private var feedback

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
                        if thread.teamEnded == true {
                            Text(L10n.ui("已结束")).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.quaternary, in: Capsule()).fixedSize()
                        }
                        if thread.pinned { Image(systemName: "pin.fill").font(.caption).accessibilityLabel(L10n.ui("已置顶")) }
                        Spacer(minLength: 4)
                        Text(InboxStyle.timestamp(thread.latestAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    HStack(spacing: 8) {
                        Group {
                            if thread.teamEnded == true || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(thread.preview ?? L10n.ui("暂无消息"))
                            } else {
                                Text("\(Text(L10n.ui("[草稿]")).foregroundStyle(.red)) \(draft)")
                            }
                        }.font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        Spacer(minLength: 4)
                        if thread.muted { Image(systemName: "bell.slash").font(.caption).accessibilityLabel(L10n.ui("免打扰")) }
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
            Button(L10n.ui("移出列表"), role: .destructive) { confirm = true }
            Button(thread.muted ? L10n.ui("恢复提醒") : L10n.ui("免打扰")) { change(.init(muted: !thread.muted)) }.tint(.orange)
        }
        .confirmationDialog(L10n.ui("从我的列表移出「{1}」？", "\(thread.title)"), isPresented: $confirm, titleVisibility: .visible) {
            Button(L10n.ui("确认移出"), role: .destructive) { change(.init(hide: true)) }
        } message: {
            Text(thread.teamEnded == true ? L10n.ui("队伍已结束，移出后将无法从消息列表回看记录。") : L10n.ui("保留聊天记录和草稿。收到新消息后会重新出现。"))
        }
        .accessibilityIdentifier("messages.thread.\(thread.id)")
        .accessibilityAction(named: Text(thread.pinned ? L10n.ui("取消置顶") : L10n.ui("置顶"))) {
            change(.init(pinned: !thread.pinned))
        }
        .accessibilityAction(named: Text(thread.muted ? L10n.ui("恢复提醒") : L10n.ui("免打扰"))) {
            change(.init(muted: !thread.muted))
        }
        .accessibilityAction(named: L10n.ui("移出列表")) { confirm = true }
        .contextMenu {
            Button(thread.pinned ? L10n.ui("取消置顶") : L10n.ui("置顶")) { change(.init(pinned: !thread.pinned)) }
            Button(thread.muted ? L10n.ui("恢复提醒") : L10n.ui("免打扰")) { change(.init(muted: !thread.muted)) }
            if thread.type == "destination" {
                Button(thread.followed ? L10n.ui("取消关注") : L10n.ui("关注")) { change(.init(followed: !thread.followed)) }
            }
            Button(L10n.ui("移出列表"), role: .destructive) { confirm = true }
        }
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
                feedback.warning(L10n.ui("会话设置已更新，请确认后重试。"), source: "chat.list")
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.list") } }
        }
    }
}
