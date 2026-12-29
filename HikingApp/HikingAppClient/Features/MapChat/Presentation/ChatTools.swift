import SwiftUI

struct ChatTool: Identifiable {
    let id = UUID()
    let name: String
    var message: ChatMessage?
    var card: ChatTeamCard?
    var resource: ChatSharedResource?
    init(_ name: String, message: ChatMessage? = nil, card: ChatTeamCard? = nil, resource: ChatSharedResource? = nil) {
        self.name = name
        self.message = message
        self.card = card
        self.resource = resource
    }
}

private struct ChatReactionMember: Decodable, Identifiable {
    let id: String
    let name: String
    let avatarUrl: String?
    let avatarLook: TrailLook?
    let key: String
    var rowID: String { id + "." + key }
}

private struct ChatForwardAttempt: Equatable {
    let room: String
    let ids: [String]
    let note: String
}

struct ChatToolView: View {
    let tool: ChatTool
    let room: ChatRoom
    var draft: Binding<String> = .constant("")
    var onSend: () -> Void = {}
    var draftRange: NSRange?
    var restoreRange: (NSRange) -> Void = { _ in }
    var allowScheduleDraft = false
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appFeedback) private var feedback
    @State private var busy = false
    @State private var picked = Set<String>()
    @State private var target: ChatThread?
    @State private var note = ""
    @State private var action = ""
    @State private var saved: [ChatSaved] = []
    @State private var next: String?
    @State private var members: [ChatReactionMember] = []
    @State private var reactionFilter = ""
    @State private var savedType = ""
    @State private var favoritesOnly = true
    @State private var pendingResource: ChatSharedResource?
    @State private var pendingPlace: ChatPlace?
    @State private var forwardAttempt: ChatForwardAttempt?
    @State private var forwardKey = UUID().uuidString
    @State private var loading = false
    @State private var refreshID = UUID()
    private let icons = ["like":"👍", "heart":"❤️", "thanks":"🙏", "laugh":"😄", "check":"✅"]
    private var remoteQuery: String {
        (tool.name == "路线" && !favoritesOnly) || tool.name == "地点" ? query : ""
    }
    private var loadKey: String {
        [refreshID.uuidString, tool.name == "收藏" ? String(runtime.personalRevision) : "", reactionFilter, savedType, String(favoritesOnly), remoteQuery].joined(separator: "/")
    }
    private var message: ChatMessage? {
        runtime.messages.first { $0.id == tool.message?.id }
    }
    private var canForward: Bool {
        guard !room.chatIsStranger, !picked.isEmpty, picked.count <= 10, selected.count == picked.count else { return false }
        return selected.allSatisfy { item in
            guard item.location == nil, item.outing != true, item.publishSeq != "0", item.roomId == room.id else { return false }
            if item.kind == "resource" { return item.resource != nil && item.resource?.unavailable != true }
            return item.mine && ["text", "image", "image_text", "album"].contains(item.kind)
        }
    }
    private var destinations: [ChatThread] {
        runtime.threads.filter { ["direct","team"].contains($0.type) && $0.folder == "main" }
    }
    @State private var confirmHide = false
    @State private var share: ChatSharedResource?
    @State private var query = ""
    @State private var resources: [ChatSharedResource] = []

    private var selected: [ChatMessage] { runtime.messages.filter { picked.contains($0.id) } }
    var body: some View {
        Group {
            if tool.name == "语音转文字" || tool.name == "展开编辑" {
                ChatDraftEditor(voice: tool.name == "语音转文字", draft: draft, selection: draftRange, onSelection: restoreRange)
            } else {
                NavigationStack {
                    content
                        .navigationTitle(L10n.ui(tool.name)).navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { dismiss() } } }
                        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
                        .disabled(busy)
                        .navigationDestination(item: $share) { ChatResourceDetail(resource: $0) }
                }
            }
        }
        .onChange(of: runtime.activeRoom?.id) { _, id in if id != room.id { dismiss() } }
        .task { if let message = tool.message { picked = [message.id] } }
        .task(id: loadKey) {
            loading = true
            next = nil
            members = []
            saved = []
            resources = []
            defer { if !Task.isCancelled { loading = false } }
            do {
                if !remoteQuery.isEmpty { try await Task.sleep(for: .milliseconds(260)) }
                try await load()
            } catch { if !Task.isCancelled { feedback.error(ChatAttachmentError.message(error), source: "chat.tools") } }
        }
        .confirmationDialog(L10n.ui("确认分享给“{1}”", "\(room.title)"), isPresented: Binding(
            get: { pendingResource != nil || pendingPlace != nil },
            set: { if !$0 { pendingResource = nil; pendingPlace = nil } }
        ), titleVisibility: .visible) {
            if let item = pendingResource {
                Button(L10n.ui("发送“") + (item.title ?? L10n.ui(tool.name)) + "”") { sendResource(item) }
            }
            if let place = pendingPlace {
                Button(L10n.ui("提到“") + place.name + "”") {
                    perform {
                        try await runtime.send(ChatSend(clientMessageId: UUID().uuidString, kind: "text",
                            body: "提到 " + place.name, topicPlaceId: place.id))
                        onSend(); dismiss()
                    }
                }
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
    }

    @ViewBuilder private var content: some View {
        switch tool.name {
        case "多选", "转发", "隐藏": selection
        case "定时消息", "定时发送":
            ChatScheduleView(room: room, draft: allowScheduleDraft ? draft : .constant(""), create: tool.name == "定时发送")
        case "集合点", "装备清单", "重要通知": ChatCardsView(room: room, tool: tool)
        case "位置": ChatTeamLocationView(room: room, onSend: onSend)
        case "查看分享":
            if let resource = tool.resource { ChatResourceDetail(resource: resource) }
        case "收藏":
            List {
                Picker(L10n.ui("收藏类型"), selection: $savedType) {
                    Text(L10n.ui("全部")).tag("")
                    Text(L10n.ui("文字")).tag("text")
                    Text(L10n.ui("图片")).tag("image")
                    Text(L10n.ui("图文")).tag("image_text")
                    Text(L10n.ui("图组")).tag("album")
                    Text(L10n.ui("分享卡片")).tag("resource")
                }
                if saved.isEmpty && !loading { Label(L10n.ui("暂无此类收藏"), systemImage: "star") }
                ForEach(saved) { row in
                    VStack(alignment: .leading) {
                        if let item = row.message {
                            Text(item.shortText).textSelection(.enabled)
                            if let resource = item.resource { Button(L10n.ui("查看详情")) { share = resource } }
                            if let body = item.body, item.kind == "text" {
                                Button(L10n.ui("加入草稿")) { draft.wrappedValue += body; dismiss() }.buttonStyle(.borderless)
                            }
                        } else { Label(L10n.ui("内容已不可用"), systemImage: "lock") }
                    }.swipeActions {
                        Button(L10n.ui("取消收藏"), role: .destructive) {
                            perform {
                                let _: ChatWriteResult = try await runtime.api.delete("me/saved/\(row.id)/")
                                refreshID = UUID()
                            }
                        }
                    }
                }
                more
            }.refreshable { refreshID = UUID() }
        case "查看回应":
            List {
                Picker(L10n.ui("回应"), selection: $reactionFilter) {
                    Text(L10n.ui("全部")).tag("")
                    ForEach((message?.reactions ?? []), id: \.key) { reaction in
                        Text((icons[reaction.key] ?? reaction.key) + " \(reaction.count)").tag(reaction.key)
                    }
                }
                .pickerStyle(.segmented)
                ForEach((message?.reactions ?? []).filter { $0.mine }, id: \.key) { reaction in
                    Button(L10n.ui("取消我的回应 ") + (icons[reaction.key] ?? reaction.key)) {
                        guard let message else { return }
                        perform {
                            let _: ChatAck = try await runtime.api.delete("rooms/\(room.id)/messages/\(message.id)/reactions/\(reaction.key)/")
                            reactionFilter = ""
                            refreshID = UUID()
                        }
                    }
                }
                if !loading && members.isEmpty { Text(L10n.ui("暂无可见回应")).foregroundStyle(.secondary) }
                ForEach(members, id: \.rowID) { author in
                    HStack {
                        ChatPortrait(name: author.name, url: author.avatarUrl, size: 38, look: author.avatarLook)
                        Text(author.name)
                        Spacer()
                        Text(icons[author.key] ?? author.key)
                    }
                }
                more
            }
        case "提到地点":
            List(room.places ?? []) { place in
                Button(place.name) { pendingPlace = place }
            }
        default:
            List {
                if tool.name == "路线" {
                    Picker(L10n.ui("路线来源"), selection: $favoritesOnly) {
                        Text(L10n.ui("我的收藏")).tag(true)
                        Text(L10n.ui("公开路线")).tag(false)
                    }.pickerStyle(.segmented)
                }
                if resources.isEmpty && !loading { Text(L10n.ui("暂无可分享的内容")).foregroundStyle(.secondary) }
                ForEach(resources.filter { query.isEmpty || ($0.title ?? "").localizedStandardContains(query) }) { item in
                    HStack {
                        Button { share = item } label: {
                            Label(item.title ?? L10n.ui("查看详情"), systemImage: item.type == "plan" ? "calendar" : item.type == "route" ? "point.topleft.down.to.point.bottomright.curvepath" : "mappin")
                                .multilineTextAlignment(.leading)
                        }.buttonStyle(.borderless)
                        Spacer()
                        Button(L10n.ui("分享")) { pendingResource = item }.buttonStyle(.bordered)
                    }
                    .swipeActions { Button(L10n.ui("分享")) { pendingResource = item }.tint(.blue) }
                }
                more
            }
            .searchable(text: $query, prompt: L10n.joining([L10n.ui("查找"), L10n.ui(tool.name)]))
            .safeAreaInset(edge: .bottom) { Text(L10n.ui("点按查看详情，分享前将确认发送到") + room.title).font(.footnote).padding() }
        }
    }

    @ViewBuilder private var more: some View {
        if loading { ProgressView() }
        else if let next { Button(L10n.ui("加载更多")) { perform { try await load(cursor: next) } } }
    }

    private var selection: some View {
        List {
            if tool.name == "多选" && action != "转发" {
                Section(L10n.ui("已选 {1} 条", "\(picked.count)")) {
                    ForEach(runtime.messages.filter { $0.publishSeq != "0" && !["revoked","withdrawn"].contains($0.kind) }.reversed()) { item in
                        Button {
                            if picked.contains(item.id) { picked.remove(item.id) }
                            else if picked.count < 20 { picked.insert(item.id) }
                        } label: {
                            Label(item.shortText, systemImage: picked.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .lineLimit(3)
                        }
                    }
                }
                Section {
                    Button(L10n.ui("收藏")) { perform { try await runtime.saveMessages(selected, room: room); dismiss() } }
                    Button(L10n.ui("转发")) { action = "转发" }.disabled(!canForward)
                    if !canForward && !picked.isEmpty { Text(L10n.ui("最多转发 10 条本人的普通文字、无位置图片或公开分享卡片")).font(.footnote) }
                    Button(L10n.ui("仅对我隐藏"), role: .destructive) { confirmHide = true }
                }.disabled(selected.isEmpty)
            } else if tool.name == "隐藏" {
                Text(tool.message?.shortText ?? "").lineLimit(4)
                Button(L10n.ui("仅对我隐藏"), role: .destructive) { confirmHide = true }
            } else {
                TextField(L10n.ui("搜索目标会话"), text: $query)
                Section(L10n.ui("将 {1} 条消息转发至", "\(selected.count)")) {
                    if !canForward { Text(L10n.ui("选中的消息包含不可转发内容")).foregroundStyle(.secondary) }
                    ForEach(destinations.filter { query.isEmpty || $0.title.localizedStandardContains(query) }) { row in
                        Button { target = row } label: {
                            HStack { Text(row.title); Spacer(); if target?.id == row.id { Image(systemName: "checkmark") } }
                        }
                    }
                }
                Section(L10n.ui("转发内容")) {
                    ForEach(selected) { item in Text(item.shortText).lineLimit(3) }
                    TextField(L10n.ui("附言（可选）"), text: $note, axis: .vertical)
                    if note.count > 200 { Text(L10n.ui("附言最多 200 字")).foregroundStyle(.red) }
                }
                if let target {
                    Button(L10n.joining([L10n.ui("确认转发到"), target.title])) {
                        let ids = selected.map(\.id)
                        perform {
                            let value = note.trimmingCharacters(in: .whitespacesAndNewlines)
                            let attempt = ChatForwardAttempt(room: target.id, ids: ids, note: value)
                            if attempt != forwardAttempt {
                                forwardAttempt = attempt
                                forwardKey = UUID().uuidString
                            }
                            let destination: ChatRoom = try await runtime.api.get("rooms/\(target.id)/")
                            guard destination.id == target.id, destination.canScheduleText, runtime.activeRoom?.id == room.id,
                                  canForward, selected.map(\.id) == ids,
                                  destinations.contains(where: { $0.id == target.id }),
                                  !selected.contains(where: { $0.media != nil }) || destination.capabilities.contains("image")
                            else { throw ChatFailure.permission }
                            let command = ChatRuntime.MessageSelection(messageIds: ids, sourceRoomId: room.id, note: value.isEmpty ? nil : value)
                            let _: ChatWriteResult = try await runtime.api.post("rooms/\(target.id)/forwards/", body: command, key: forwardKey)
                            dismiss()
                        }
                    }.disabled(note.count > 200 || !canForward || !destinations.contains(where: { $0.id == target.id }))
                }
            }
        }.confirmationDialog(L10n.ui("隐藏后仅自己不可见，此操作不能撤销"), isPresented: $confirmHide, titleVisibility: .visible) {
            Button(L10n.ui("确认隐藏"), role: .destructive) {
                perform { try await runtime.hideMessages(selected.map(\.id), room: room); dismiss() }
            }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard room.id == runtime.activeRoom?.id else { throw ChatFailure.stale }
                try await operation()
            } catch { if !Task.isCancelled { feedback.error(ChatAttachmentError.message(error), source: "chat.tools") } }
        }
    }

    private func sendResource(_ row: ChatSharedResource) {
        perform {
            if let routeID = row.routeId {
                let live = try await HikingDiscoveryReader.$intent.withValue(.refresh) {
                    try await runtime.destinationAPI.routeMetadata(routeID: routeID)
                }
                guard live.versionId == row.versionId else { throw ChatFailure.stale }
            } else if let planID = row.planId {
                _ = try await runtime.destinationAPI.plan(planID)
            } else if let placeID = row.destinationId {
                _ = try await runtime.destinationAPI.destination(placeID)
            }
            guard runtime.activeRoom?.id == room.id, room.chatAllowsSend else { throw ChatFailure.stale }
            var command = row
            command.title = nil
            try await runtime.send(ChatSend(clientMessageId: UUID().uuidString, kind: "resource", resource: command))
            onSend()
            dismiss()
        }
    }

    private func load(cursor: String? = nil) async throws {
        let client = runtime.destinationAPI
        let request = loadKey
        switch tool.name {
        case "收藏":
            let db = try await runtime.store()
            let checkpoint = try await db.privateCursor()
            let page: ChatResultPage<ChatSaved> = try await runtime.api.get("me/saved/", query: ["cursor":cursor, "type":savedType.isEmpty ? nil : savedType])
            guard request == loadKey, !Task.isCancelled else { return }
            try await db.indexSaved(page.items, after: checkpoint)
            guard request == loadKey, !Task.isCancelled else { return }
            saved += page.items.filter { item in !saved.contains(where: { $0.id == item.id }) }
            next = page.next
        case "查看回应":
            guard let message = tool.message else { return }
            struct Response: Decodable { let members: [ChatReactionMember]; let next: String? }
            let page: Response = try await runtime.api.get("rooms/\(room.id)/messages/\(message.id)/reactions/", query: ["cursor": cursor, "key":reactionFilter.isEmpty ? nil : reactionFilter])
            guard request == loadKey, !Task.isCancelled else { return }
            members += page.members.filter { member in !members.contains(where: { $0.rowID == member.rowID }) }
            next = page.next
        case "路线":
            let routes: [HikingPublishedRoute]
            if favoritesOnly {
                let page = try await client.favorites(cursor: cursor)
                guard request == loadKey, !Task.isCancelled else { return }
                routes = page.items.compactMap { $0.available ? $0.route : nil }
                next = page.nextCursor
            } else {
                let page = try await client.homeRoutes(query: query, limit: 30, cursor: cursor)
                guard request == loadKey, !Task.isCancelled else { return }
                routes = page.items
                next = page.nextCursor
            }
            resources += routes.map { ChatSharedResource(type: "route", routeId: $0.id, versionId: $0.versionId, title: $0.title) }
        case "地点":
            let page = try await client.destinations(query: query, cursor: cursor)
            guard request == loadKey, !Task.isCancelled else { return }
            resources += page.items.map { ChatSharedResource(type: "destination", destinationId: $0.id, title: $0.name) }
            next = page.nextCursor
        case "行程":
            let page = try await client.plans(cursor: cursor)
            guard request == loadKey, !Task.isCancelled else { return }
            resources += page.items.map { ChatSharedResource(type: "plan", planId: $0.id, title: $0.title) }
            next = page.nextCursor
        default: break
        }
    }
}

struct ChatResourceDetail: View {
    let resource: ChatSharedResource
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.hikingPlanningActions) private var planning
    @State private var route: HikingPublishedRoute?
    @State private var destination: HikingDestination?
    @State private var error: String?

    var body: some View {
        Group {
            if let plan = resource.planId {
                HikingPlanDetailView(api: runtime.destinationAPI, planID: plan, onStart: planning.start, onSignIn: planning.signIn)
            } else if let route {
                HikingPublishedRouteView(api: runtime.destinationAPI, initial: route)
            } else if let destination {
                HikingDestinationDetailView(api: runtime.destinationAPI, initial: destination, selectRoute: nil)
            } else if let error {
                ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
            } else { ProgressView() }
        }.task(id: resource.id) {
            do {
                if let id = resource.versionId {
                    route = try await runtime.destinationAPI.routeMetadata(versionID: id)
                } else if let id = resource.destinationId {
                    destination = try await runtime.destinationAPI.destination(id)
                }
            } catch { self.error = ChatAttachmentError.message(error) }
        }
    }
}
