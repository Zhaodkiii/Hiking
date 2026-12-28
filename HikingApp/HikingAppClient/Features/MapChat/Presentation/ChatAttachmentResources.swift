import SwiftUI

struct ChatAttachmentResources: View {
    let name: String
    let room: ChatRoom
    let draft: Binding<String>
    let finish: () -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.attachmentSearch) private var query
    @State private var choice: AttachmentSource?
    @State private var loaded: AttachmentRead?
    @State private var page = AttachmentPage(items: [])
    @State private var request = UUID()
    @State private var loading = true
    @State private var problem: String?
    @State private var selected: String?
    @State private var detail: ChatSharedResource?
    @State private var sending = false
    @State private var actionFailure: String?
    @State private var submit: Task<Void, Never>?

    private var recent: [AttachmentSummary] {
        guard name == "路线" || name == "行程" else { return [] }
        let kind = name == "路线" ? "route" : "plan"
        var seen = Set<String>()
        return runtime.messages.reversed().compactMap { message in
            guard message.roomId == room.id, message.kind == "resource", message.publishSeq != "0",
                  let item = message.resource, item.type == kind, seen.insert(item.id).inserted else { return nil }
            return AttachmentSummary.recent(item)
        }
    }

    private var options: [AttachmentSource] {
        AttachmentSource.choices(name, hasRecent: !recent.isEmpty)
    }
    private var source: AttachmentSource {
        if let choice, options.contains(choice) { return choice }
        return options[0]
    }
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var key: AttachmentRead {
        AttachmentRead(epoch: runtime.generation, room: room.id, visibility: room.visibilityRevision,
                       source: source, query: source.publicCatalog ? search : "", cursor: nil,
                       privateRevision: source == .saved ? runtime.personalRevision : 0)
    }
    private var rows: [AttachmentSummary] {
        let values = source == .recent ? recent : (loaded == key ? page.items : [])
        return source.publicCatalog ? values : values.filter { $0.matches(search) }
    }

    var body: some View {
        List {
            if options.count > 1 {
                Picker(name, selection: Binding(get: { source }, set: { choice = $0 })) {
                    ForEach(options, id: \.self) { item in Text(L10n.ui(item.rawValue)).tag(item) }
                }.pickerStyle(.segmented).listRowSeparator(.hidden)
            }
            if loaded == key, let problem {
                HStack {
                    Label(problem, systemImage: "exclamationmark.circle")
                    Spacer()
                    Button(L10n.ui("重试")) { Task { await read(refresh: true) } }.disabled(loading)
                }.font(.subheadline).accessibilityIdentifier("attachment.retry")
            } else if page.cached && source != .recent {
                Label(L10n.ui("正在显示本地记录，分享时将重新核实"), systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }
            if loaded != key || loading {
                HStack { ProgressView(); Text(L10n.joining([L10n.ui("正在读取"), L10n.ui(source.rawValue)])).foregroundStyle(.secondary) }
                    .font(.subheadline).listRowSeparator(.hidden)
            } else if rows.isEmpty && problem == nil {
                empty
            }
            ForEach(rows) { row in
                resourceCard(row)
                    .swipeActions {
                        if let saved = row.saved {
                            Button(L10n.ui("取消收藏"), role: .destructive) { remove(saved) }
                        }
                    }
            }
            if !loading && page.next != nil && loaded == key {
                Button(L10n.ui("加载更多")) { Task { await read(more: true) } }
            }
        }
        .listStyle(.plain)
        .navigationDestination(item: $detail) { ChatResourceDetail(resource: $0) }
        .scrollDismissesKeyboard(.immediately)
        .disabled(sending)
        .refreshable { await read(refresh: true) }
        .task(id: key) { await read() }
        .onChange(of: search) { selected = nil }
        .onChange(of: runtime.offline) { _, offline in
            if !offline && (page.cached || problem != nil) { Task { await read(refresh: true) } }
        }
        .onDisappear { submit?.cancel() }
    }

    @ViewBuilder private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: search.isEmpty ? "tray" : "magnifyingglass").font(.title2).foregroundStyle(.secondary)
            if !search.isEmpty {
                Text(L10n.ui("没有匹配的内容"))
                if page.next != nil { Text(L10n.ui("可以继续加载更多结果")).font(.caption) }
            } else {
                switch source {
                case .places:
                    Text(L10n.ui("本群暂无可提到的地点"))
                    Button(L10n.ui("分享公开地点")) { choice = .destinations }
                case .favorites:
                    Text(L10n.ui("暂无可分享的收藏路线"))
                    Button(L10n.ui("浏览公开路线")) { choice = .routes }
                case .saved: Text(L10n.ui("还没有收藏消息"))
                case .organized, .joined:
                    Text(L10n.ui("暂无可分享的公开行程"))
                    Button(L10n.ui("浏览公开行程")) { choice = .plans }
                default: Text(L10n.ui("暂无可分享的") + L10n.ui(name))
                }
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30).listRowSeparator(.hidden)
    }

    @ViewBuilder private func resourceCard(_ row: AttachmentSummary) -> some View {
        let isSelected = selected == row.id
        let isText = row.saved?.message?.kind == "text"
        let canShare = row.topicID != nil || (row.resource != nil && row.resource?.unavailable != true && !room.chatIsStranger)
        VStack(alignment: .leading, spacing: 12) {
            Button {
                selected = isSelected ? nil : row.id
                actionFailure = nil
            } label: {
                HStack(spacing: 12) {
                    AttachmentBadge(row: row)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(.headline).lineLimit(isSelected ? nil : 2)
                        Text(row.subtitle).font(.subheadline).foregroundStyle(.secondary)
                        if let text = row.footnote { Text(text).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isSelected ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if isSelected {
                if let actionFailure { Text(actionFailure).font(.callout).foregroundStyle(.secondary) }
                if isText, let body = row.saved?.message?.body {
                    Button(L10n.ui("加入草稿")) {
                        guard runtime.activeRoom?.id == room.id else { return }
                        draft.wrappedValue += body
                        finish()
                    }.buttonStyle(.bordered)
                } else if canShare {
                    HStack {
                        if let resource = row.resource {
                            Button(L10n.ui("查看详情")) { detail = resource }.buttonStyle(.borderless)
                        }
                        Text((row.topicID != nil ? L10n.ui("提到地点 · ") : L10n.ui("分享到 ")) + room.title)
                            .font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                        Spacer()
                        if sending { ProgressView() }
                        Button(L10n.ui("确认发送")) { send(row) }.buttonStyle(.borderedProminent)
                    }
                } else if row.saved?.message != nil {
                    Text(L10n.ui("此内容不支持直接分享")).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 5)
    }

    private func read(refresh: Bool = false, more: Bool = false) async {
        let token = UUID()
        let current = key
        let api = runtime
        var lookup = current
        if more { guard !loading, let next = page.next else { return }; lookup = current.withCursor(next) }
        request = token
        if loaded != current {
            selected = nil
            loaded = current
            page = current.source == .places ? ChatAttachmentCatalog.topics(room) : AttachmentPage(items: [])
        }
        problem = nil
        loading = true
        defer { if token == request { loading = false } }
        guard current.source != .recent else { return }
        let catalog = ChatAttachmentCatalog.instance(api)
        let descriptor = lookup
        do {
            if !refresh && !more && !current.query.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
            if !refresh, !more, current.source.publicCatalog, page.items.isEmpty,
               let local = try? await HikingDiscoveryReader.$intent.withValue(.localOnly, operation: {
                   try await ChatAttachmentCatalog.fetch(current, runtime: api)
               }), request == token, key == current {
                page = local
            }
            try Task.checkCancellation()
            let result = try await catalog.read(descriptor, refresh: refresh) {
                if refresh {
                    return try await HikingDiscoveryReader.$intent.withValue(.refresh) {
                        try await ChatAttachmentCatalog.fetch(descriptor, runtime: api)
                    }
                }
                return try await ChatAttachmentCatalog.fetch(descriptor, runtime: api)
            }
            guard request == token, current == key, !Task.isCancelled else { return }
            page = more ? page.merging(result) : result
        } catch {
            guard request == token, current == key, !Task.isCancelled, !(error is CancellationError) else { return }
            if case DestinationAPIError.http(let status, _) = error, [401,403,404,410].contains(status) {
                page = AttachmentPage(items: [])
            }
            if source == .saved { page = AttachmentPage(items: []) }
            problem = ChatAttachmentError.message(error)
        }
    }

    private func remove(_ saved: ChatSaved) {
        guard !sending else { return }
        sending = true
        submit = Task {
            defer { sending = false }
            do {
                let _: ChatWriteResult = try await runtime.api.delete("me/saved/\(saved.id)/")
                page.items.removeAll { $0.id == saved.id }
                await read(refresh: true)
            } catch { if !Task.isCancelled { problem = ChatAttachmentError.message(error) } }
        }
    }

    private func send(_ row: AttachmentSummary) {
        guard !sending else { return }
        let current = key
        sending = true
        actionFailure = nil
        submit = Task {
            defer { sending = false }
            do {
                let command = try await HikingDiscoveryReader.$intent.withValue(.refresh) {
                    try await verifiedCommand(row)
                }
                try Task.checkCancellation()
                guard current == key, let active = runtime.activeRoom, active.id == room.id, active.chatAllowsSend,
                      active.visibilityRevision == room.visibilityRevision, active.team?.membershipEpoch == room.team?.membershipEpoch
                else { throw ChatFailure.stale }
                try await runtime.send(command)
                if runtime.activeRoom?.id == room.id && !Task.isCancelled { finish() }
            } catch {
                if !Task.isCancelled { actionFailure = ChatAttachmentError.message(error) }
            }
        }
    }

    private func verifiedCommand(_ row: AttachmentSummary) async throws -> ChatSend {
        let id = UUID().uuidString
        if let topic = row.topicID {
            let live: ChatRoom = try await runtime.api.get("rooms/\(room.id)/")
            guard live.id == room.id, live.visibilityRevision == room.visibilityRevision,
                  live.places?.contains(where: { $0.id == topic && $0.name == row.title }) == true else { throw ChatFailure.stale }
            return ChatSend(clientMessageId: id, kind: "text", body: "提到 " + row.title, topicPlaceId: topic)
        }
        guard let item = row.resource, item.unavailable != true, !room.chatIsStranger else { throw ChatFailure.permission }
        let api = runtime.destinationAPI
        let payload: ChatSharedResource
        if let route = item.routeId {
            let live = try await HikingDiscoveryReader.$intent.withValue(.refresh) {
                try await api.routeMetadata(routeID: route)
            }
            guard live.id == route, live.versionId == item.versionId, live.demo != true, live.coverage == "complete"
            else { throw ChatFailure.stale }
            payload = .init(type: "route", routeId: route, versionId: live.versionId)
        } else if let plan = item.planId {
            let live = try await api.plan(plan)
            guard live.id == plan, AttachmentSummary.plan(live) != nil else { throw ChatFailure.stale }
            payload = .init(type: "plan", planId: plan)
        } else if let place = item.destinationId {
            let live = try await api.destination(place)
            guard live.id == place, live.status == "published" else { throw ChatFailure.stale }
            payload = .init(type: "destination", destinationId: place)
        } else { throw ChatFailure.stale }
        return ChatSend(clientMessageId: id, kind: "resource", resource: payload)
    }
}

private extension AttachmentRead {
    func withCursor(_ value: String) -> Self {
        Self(epoch: epoch, room: room, visibility: visibility, source: source,
             query: query, cursor: value, privateRevision: privateRevision)
    }
}

private struct AttachmentBadge: View {
    let row: AttachmentSummary
    var body: some View {
        let tint: Color = row.resource?.type == "plan" ? .orange : row.saved == nil ? .teal : .yellow
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(tint.opacity(0.13))
            if row.path.isEmpty {
                Image(systemName: row.icon).font(.title2).foregroundStyle(tint)
            } else {
                Canvas { context, size in
                    for line in row.path where line.count >= 2 {
                        let points = line.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                        var path = Path()
                        path.addLines(points)
                        context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    }
                }.padding(9)
            }
        }.frame(width: 58, height: 58).accessibilityHidden(true)
    }
}
