import SwiftUI

struct NoticeCenterView: View {
    @Environment(\.appFeedback) private var feedback
    @Environment(ChatRuntime.self) private var runtime
    @State private var unread: Bool
    init(unread: Bool = false) {
        _unread = State(initialValue: unread)
    }
    @State private var group = "all"
    @State private var count: Int?
    @State private var confirm = false
    @State private var selection: [String] = []
    @State private var snapshot: NoticeValue = .null
    @State private var hiding: ServiceNotice?
    @State private var busy = false
    @State private var restore: NoticeValue?
    private let groups = ["all": L10n.ui("全部类型"), "trip": L10n.ui("队伍与行程"), "system": L10n.ui("系统与安全"), "social": L10n.ui("互动"), "operation": L10n.ui("订阅")]
    private var service: NoticeSession? { NoticeHub.shared.current }

    var body: some View {
        Group {
            if let service {
                list(service)
            } else {
                ContentUnavailableView(L10n.ui("登录后查看通知"), systemImage: "lock")
            }
        }
        .navigationTitle(L10n.ui("通知中心"))
        .settingsSurface()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu(L10n.ui("通知选项"), systemImage: "ellipsis.circle") {
                    Picker(L10n.ui("通知类型"), selection: $group) {
                        ForEach(["all", "trip", "system", "social", "operation"], id: \.self) { key in
                            Text(groups[key] ?? key).tag(key)
                        }
                    }
                    Button(group == "all" ? L10n.ui("全部标为已读") : L10n.ui("将本组标为已读"), systemImage: "checkmark.circle") {
                        guard let service else { return }
                        Task {
                            selection = filtered(service).filter { !$0.read }.map(\.id)
                            let requested = group
                            let body: NoticeValue = [
                                "mode": "bootstrap", "group": .string(group), "page_size": .number(1),
                            ]
                            let response = try? await service.request(.init("sync/", "POST", body))
                            guard requested == group, service.alive else { return }
                            snapshot = response?["snapshot"] ?? .null
                            count = snapshot == .null ? selection.count : Int(response?["scoped_unread"].text ?? "")
                            if count == 0 {
                                feedback.info(L10n.ui("当前筛选下没有未读通知"), source: "notice.center")
                                return
                            }
                            confirm = true
                        }
                    }.disabled(service?.counters["service_unread"].integer == 0)
                    NavigationLink {
                        NoticeSettingsView()
                    } label: {
                        Label(L10n.ui("消息通知设置"), systemImage: "gear")
                    }
                }
            }
        }
        .confirmationDialog(
            L10n.ui("将{1}的{2}通知标为已读？", "\(groups[group] ?? L10n.ui("当前分组"))", "\(count.map { L10n.ui(" {1} 条", "\($0)") } ?? "")"), isPresented: $confirm,
            titleVisibility: .visible
        ) {
            Button(L10n.ui("标为已读")) {
                guard let service else { return }
                Task {
                    if snapshot != .null {
                        await service.submit(.init("read/", "POST", ["snapshot": snapshot]))
                    } else {
                        for start in stride(from: 0, to: selection.count, by: 100) {
                            let ids = selection.dropFirst(start).prefix(100).map(NoticeValue.string)
                            await service.submit(.init("read/", "POST", ["ids": .list(ids)]))
                        }
                    }
                    try? await runtime.refreshThreads()
                }
            }
        } message: {
            Text(snapshot == .null ? L10n.ui("当前仅标记已加载的通知。不影响聊天、邀请和审核事项。") : L10n.ui("不影响聊天记录、邀请和待审核事项。"))
        }
    }

    private func sectionTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return L10n.ui("今天") }
        if Calendar.current.isDateInYesterday(date) { return L10n.ui("昨天") }
        return date.formatted(.dateTime.year().month().day())
    }

    private func filtered(_ service: NoticeSession) -> [ServiceNotice] {
        service.notices.filter {
            (group == "all" || group == $0.group) && (!unread || !$0.read && !service.pendingIDs.contains($0.id))
        }
    }

    private func list(_ service: NoticeSession) -> some View {
        let items = filtered(service)
        let days = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
        return List {
            if group != "all" {
                Button(L10n.ui("清除筛选 · {1}", "\(groups[group] ?? "")"), systemImage: "xmark.circle") { group = "all" }
            }
            NoticeStatus(service: service)
            if items.isEmpty {
                Group {
                    if service.syncing && service.entries.isEmpty {
                        ProgressView(L10n.ui("正在同步通知")).frame(maxWidth: .infinity, minHeight: 160)
                    } else if (service.failed || !service.online) && service.entries.isEmpty {
                        ContentUnavailableView {
                            Label(L10n.ui("暂时无法同步"), systemImage: "wifi.slash")
                        } description: {
                            Text(L10n.ui("请检查网络后重试"))
                        } actions: {
                            Button(L10n.ui("重新加载")) { Task { await service.refresh(force: true) } }
                        }
                    } else {
                        ContentUnavailableView {
                            Label(
                                service.hasOlder ? L10n.ui("当前页面没有匹配的通知") : unread ? L10n.ui("已全部读完") : L10n.ui("暂无通知"),
                                systemImage: unread ? "checkmark.circle" : "bell")
                        } description: {
                            if service.hasOlder { Text(L10n.ui("可以继续加载更早的通知。")) } else if !unread { Text(L10n.ui("行程和互动提醒会显示在这里。")) }
                        } actions: {
                            if unread {
                                Button(L10n.ui("查看全部")) { unread = false }
                            } else if !service.hasOlder {
                                NavigationLink(L10n.ui("通知设置")) { NoticeSettingsView() }
                            }
                        }
                    }
                }
                .listRowSeparator(.hidden)
                .frame(maxWidth: .infinity, minHeight: 390)
            }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(sectionTitle(day)) {
                    ForEach(days[day] ?? []) { item in
                        NavigationLink {
                            ServiceNoticeDetail(id: item.id)
                        } label: {
                            NoticeCell(item: item, pending: service.pendingIDs.contains(item.id))
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(L10n.ui("移出"), role: .destructive) { visibility(service, item: item, hidden: true) }
                            if !item.read {
                                Button(L10n.ui("标为已读")) { Task { await mark(service, item.id) } }.tint(.blue)
                            }
                        }
                        .onAppear {
                            if service.hasOlder, item.id == items.dropLast(5).last?.id {
                                Task { await service.refresh(older: true) }
                            }
                        }
                    }
                }
            }
            if service.hasOlder {
                Button(L10n.ui("加载更早通知")) { Task { await service.refresh(older: true) } }
                    .disabled(service.syncing)
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker(L10n.ui("状态"), selection: $unread) {
                Text(L10n.ui("全部")).tag(false)
                Text(L10n.ui("未读")).tag(true)
            }.pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 8)
            .background(SettingsTheme.canvas)
            .reserveFeedbackSpace()
        }
        .task { await service.refresh() }
        .refreshable { await service.refresh(force: true) }
        .safeAreaInset(edge: .bottom) {
            if let hiding, let restore {
                HStack {
                    Text(L10n.ui("已从我的通知中移出"))
                    Spacer()
                    Button(L10n.ui("撤销")) { visibility(service, item: hiding, hidden: false) }
                }
                .padding().background(.regularMaterial, in: .rect(cornerRadius: 18)).padding()
                .task(id: restore["undo_ref"].text) {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self.restore = nil
                }
            }
        }
    }

    private func mark(_ service: NoticeSession, _ id: String) async {
        await service.submit(.init("read/", "POST", ["ids": .list([.string(id)])]))
        try? await runtime.refreshThreads()
    }
    private func visibility(_ service: NoticeSession, item: ServiceNotice, hidden: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            var body: NoticeValue = ["hidden": .flag(hidden)]
            if hidden {
                guard let entry = service.entries.first(where: { $0["id"].text == item.id }) else { return }
                body["revision"] = entry["revision"]
            } else if let restore {
                body["revision"] = restore["revision"]
                body["undo_ref"] = restore["undo_ref"]
            }
            do {
                let result = try await service.request(.init("items/\(item.id)/visibility/", "POST", body))
                hiding = item
                restore = hidden ? result : nil
                await service.refresh(force: true)
            } catch {
                service.queueMessage = hidden ? L10n.ui("移出失败，联网后重试") : L10n.ui("无法撤销，请刷新通知")
            }
        }
    }
}

private struct NoticeCell: View {
    let item: ServiceNotice
    let pending: Bool
    @Environment(\.dynamicTypeSize) private var size
    private var icon: String {
        switch item.group {
        case "trip": "figure.hiking"
        case "social": "person.2.fill"
        case "operation": "megaphone.fill"
        default: "bell.fill"
        }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityHidden(true).foregroundStyle(.tint)
                .frame(width: 40, height: 40).background(.tint.opacity(0.1), in: .circle)
            VStack(alignment: .leading, spacing: 5) {
                let layout =
                    size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Text(item.title).font(.headline).lineLimit(size.isAccessibilitySize ? nil : 1)
                    if !size.isAccessibilitySize { Spacer() }
                    HStack(spacing: 6) {
                        if !item.read && !pending {
                            Circle().fill(.red).frame(width: 9, height: 9).accessibilityLabel(L10n.ui("未读"))
                        }
                        Text(item.date, style: .time).font(.caption).foregroundStyle(.secondary)
                    }.fixedSize()
                }
                Text(item.summary).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(size.isAccessibilitySize ? nil : 2)
                if pending { Text(L10n.ui("已读待同步")).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(minHeight: 54).accessibilityElement(children: .combine)
    }
}

struct NoticeStatus: View {
    let service: NoticeSession
    var body: some View {
        if !service.online {
            Label(L10n.ui("当前离线 · {1}", "\(service.verified?.formatted() ?? L10n.ui("等待首次同步"))"), systemImage: "wifi.slash")
                .font(.footnote).foregroundStyle(.secondary)
                .preference(key: PageOfflineStatus.self, value: true)
        } else if service.failed && !service.entries.isEmpty {
            Button(L10n.ui("部分通知暂不可用 · 重试")) { Task { await service.refresh(force: true) } }
        }
        if let failure = service.failedAction {
            NoticeActionProblem(service: service, failure: failure)
        }
        if let text = service.queueMessage {
            Button(text + L10n.ui(" · 重新检查")) {
                service.queueMessage = nil
                Task {
                    await service.flush()
                    await service.refresh(force: true)
                }
            }.font(.footnote)
        } else if service.pendingCount > 0 {
            Label(L10n.ui("有 {1} 项操作待同步", "\(service.pendingCount)"), systemImage: "clock").font(.footnote)
        }
    }
}

struct ServiceNoticeDetail: View {
    let id: String
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    static func source(_ group: String) -> String {
        switch group {
        case "trip": L10n.ui("队伍与行程")
        case "social": L10n.ui("社交互动")
        case "operation": L10n.ui("订阅推荐")
        default: L10n.ui("徒步 · 系统与安全", L10n.appName)
        }
    }
    @State private var detail: NoticeValue?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        Group {
            if let detail, let service = NoticeHub.shared.current {
                let item = detail["notice"]
                let ref = detail["route_ref"].text
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(item["title"].text).font(.title2.bold())
                        if let date = try? ChatWire.date(item["sort_at"].text) {
                            Text(date, format: .dateTime.year().month().day().hour().minute()).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        LabeledContent(L10n.ui("来源"), value: Self.source(item["group"].text))
                        Text(item["summary"].text)
                        if detail["current_state"].text == "revoked" {
                            Label(L10n.ui("通知已撤销"), systemImage: "bell.slash")
                        }
                        if detail["current_state"].text != "revoked",
                            NoticeCard.valid(ref) && detail["allowed_actions"].values.contains("open")
                        {
                            Button(L10n.ui("查看最新详情"), systemImage: "arrow.right.circle") { Task { await service.resolve(ref) } }
                                .buttonStyle(.borderedProminent)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .task(id: phase) {
                    guard phase == .active, !item["read"].bool() else { return }
                    await service.submit(.init("read/", "POST", ["ids": .list([.string(id)])]))
                    try? await runtime.refreshThreads()
                }
            } else if failed {
                ContentUnavailableView {
                    Label(L10n.ui("暂时无法查看通知"), systemImage: "bell.slash")
                } description: {
                    Text(L10n.ui("请检查网络，或确认通知仍在有效期内。"))
                } actions: {
                    Button(L10n.ui("重试")) { attempt += 1 }
                }
            } else {
                ProgressView(L10n.ui("正在核验通知"))
            }
        }
        .navigationTitle(L10n.ui("通知详情"))
        .settingsSurface()
        .task(id: "\(attempt)-\(phase)") {
            guard phase == .active else {
                detail = nil
                return
            }
            guard let service = NoticeHub.shared.current, UUID(uuidString: id) != nil else {
                failed = true
                return
            }
            do {
                failed = false
                detail = try await service.request(.init("items/\(id)/"))
            } catch { failed = true }
        }
    }
}

struct NoticeActionProblem: View {
    let service: NoticeSession
    let failure: NoticeValue
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(failure["message"].text, systemImage: "exclamationmark.bubble")
                .font(.subheadline).foregroundStyle(.primary)
            HStack {
                if NoticeCard.valid(failure["route_ref"].text) {
                    Button(L10n.ui("查看会话")) { Task { await service.resolve(failure["route_ref"].text) } }
                }
                Spacer()
                Button(L10n.ui("关闭")) { Task { await service.clearFailedAction() } }
            }.frame(minHeight: 44).buttonStyle(.borderless)
        }.padding(.horizontal).padding(.top, 10)
            .background(.orange.opacity(0.1), in: .rect(cornerRadius: 16))
    }
}
