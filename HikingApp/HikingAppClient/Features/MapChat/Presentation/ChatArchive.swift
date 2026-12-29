import SwiftUI

struct ChatArchiveTarget: Identifiable, Hashable {
    let anchor: String?
    var id: String { anchor ?? "archive" }
}

struct ChatArchive: View {
    let room: ChatRoom
    let anchor: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ArchivePage(room: room, anchor: anchor)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { dismiss() } }
                }
        }
    }
}

private struct ArchivePage: View {
    let room: ChatRoom
    let anchor: String?
    @Environment(ChatRuntime.self) private var runtime
    @State private var scope = "all"
    @State private var kind = "all"
    @State private var selectDate = false
    @State private var day = Date()
    @State private var place = ""
    @State private var keyword = ""
    @State private var records: [ChatMessage] = []
    @State private var loading = false
    @State private var next: String?
    @State private var failure: String?
    @State private var selected: ChatArchiveTarget?
    @State private var profile: ChatAuthor?
    @State private var taskID = UUID()
    @State private var loaded: Filter?
    private var term: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var timezone: TimeZone { TimeZone(identifier: room.timezone) ?? .current }
    private var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timezone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
    private struct Filter: Equatable {
        var term: String
        var date: String?
        var kind: String
        var scope: String
        var place: String?
        var revision: Int
        var offline: Bool
    }
    private var filter: Filter {
        Filter(term: term, date: selectDate ? formatter.string(from: day) : nil,
               kind: kind, scope: scope, place: place.isEmpty ? nil : place,
               revision: runtime.archiveRevision, offline: runtime.offline)
    }
    private var groups: [(String, [ChatMessage])] {
        let format = formatter
        let result = Dictionary(grouping: records) { message in
            ChatDate.parse(message.publishedAt).map(format.string(from:)) ?? ""
        }
        return result.sorted { anchor == nil ? $0.key > $1.key : $0.key < $1.key }
    }

    var body: some View {
        ScrollViewReader { reader in
            List {
                if anchor == nil { filters }
                if runtime.offline { Text(L10n.ui("仅搜索本机已保存且仍可查看的消息")).font(.footnote).foregroundStyle(.secondary) }
                ForEach(groups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1) { message in
                            row(message).id(message.id)
                                .listRowBackground(message.id == anchor ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground))
                        }
                    }
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let failure {
                    Button(failure + L10n.ui(" · 重试")) { Task { await load(more: next != nil) } }
                } else if next != nil {
                    Button(L10n.ui("加载更多")) { Task { await load(more: true) } }
                } else if records.isEmpty {
                    Text(anchor == nil ? L10n.ui("暂无匹配记录") : L10n.ui("原消息已不可查看")).foregroundStyle(.secondary)
                }
            }
            .task(id: filter) {
                if loaded == filter { return }
                await load(more: false)
                if !Task.isCancelled, let anchor { reader.scrollTo(anchor, anchor: .center) }
            }
        }
        .navigationTitle(anchor == nil ? L10n.ui("查找聊天记录") : L10n.ui("原消息上下文"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $profile) { ChatProfilePage(room: room, author: $0) }
        .navigationDestination(item: $selected) { ArchivePage(room: room, anchor: $0.anchor) }
    }

    @ViewBuilder private var filters: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.ui("搜索聊天记录"), text: $keyword)
            if !keyword.isEmpty {
                Button(L10n.ui("清除"), systemImage: "xmark.circle.fill") { keyword = "" }.labelStyle(.iconOnly)
            }
        }
        Picker(L10n.ui("内容类型"), selection: $kind) {
            Text(L10n.ui("全部")).tag("all")
            Text(L10n.ui("图片")).tag("media")
            Text(L10n.ui("位置")).tag("location")
        }.pickerStyle(.segmented)
        DisclosureGroup(L10n.ui("筛选记录")) {
            Picker(L10n.ui("范围"), selection: $scope) {
                Text(L10n.ui("全部")).tag("all")
                Text(L10n.ui("我发送的")).tag("mine")
                Text(L10n.ui("回复我的")).tag("replies")
            }
            Toggle(L10n.ui("按日期筛选"), isOn: $selectDate)
            if selectDate {
                DatePicker(L10n.ui("日期"), selection: $day, displayedComponents: .date)
                    .environment(\.timeZone, timezone)
            }
            if let places = room.places, !places.isEmpty {
                Picker(L10n.ui("提到地点"), selection: $place) {
                    Text(L10n.ui("全部")).tag("")
                    ForEach(places) { Text($0.name).tag($0.id) }
                }
            }
        }
    }

    private func row(_ message: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let author = message.author {
                Button { profile = author } label: {
                    ChatPortrait(name: author.name, url: author.avatarUrl, size: 38, look: author.avatarLook).frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityHint(L10n.ui("查看个人主页"))
            }
            VStack(alignment: .leading, spacing: 6) {
                if anchor == nil {
                    Button { selected = ChatArchiveTarget(anchor: message.id) } label: {
                        summary(message)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(L10n.ui("查看原消息上下文"))
                } else {
                    summary(message)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(message.id == anchor ? .isSelected : [])
                }
                if let media = message.media {
                    ChatImage(attachment: media, hiddenInitially: room.chatIsStranger && !message.mine, archivedID: message.id)
                        .id(media.id)
                }
            }
        }
    }

    private func summary(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(message.mine ? L10n.ui("我") : (message.author?.name ?? L10n.ui("用户")))
                Spacer()
                Text(ChatDate.display(message.publishedAt))
            }.font(.caption).foregroundStyle(.secondary)
            if message.media == nil || message.body != nil { highlighted(message.shortText) }
            if let location = message.location { Text(location.label).font(.footnote) }
        }.contentShape(Rectangle())
    }

    private func highlighted(_ value: String) -> Text {
        var text = AttributedString(value)
        if !term.isEmpty, let range = text.range(of: term, options: [.caseInsensitive, .widthInsensitive]) {
            text[range].backgroundColor = .yellow.opacity(0.4)
        }
        return Text(text)
    }

    private func local(_ key: Filter) -> [ChatMessage] {
        let format = formatter
        let messages = runtime.messages.filter { $0.roomId == room.id && $0.publishSeq != "0" }
        if let anchor {
            return messages.contains(where: { $0.id == anchor }) ? messages : []
        }
        let mine = Set(messages.filter(\.mine).map(\.id))
        return messages.reversed().filter { message in
            if key.kind == "location" && message.location == nil && message.pin == nil { return false }
            if key.kind == "media" && message.media == nil { return false }
            if key.scope == "mine" && !message.mine { return false }
            if key.scope == "replies" && !mine.contains(message.replyTo?.id ?? "") { return false }
            if let place = key.place, message.topic?.id != place { return false }
            if let date = key.date, ChatDate.parse(message.publishedAt).map(format.string(from:)) != date { return false }
            return key.term.isEmpty || message.body?.localizedStandardContains(key.term) == true
        }
    }

    private func load(more: Bool) async {
        let key = filter
        let id = UUID()
        taskID = id
        loading = true
        failure = nil
        defer { if id == taskID { loading = false } }
        if !more {
            next = nil
            records = local(key)
            loaded = nil
        }
        guard key.term.count <= 64 else { failure = L10n.ui("关键词最多 64 个字符"); return }
        do {
            if key.offline {
                if let anchor {
                    let window = try await runtime.store().localContext(room, anchor: anchor)
                    guard taskID == id, !Task.isCancelled else { return }
                    records = window
                } else {
                    if !key.term.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                    let query = ChatArchiveQuery(term: key.term, day: key.date, kind: key.kind,
                                                 scope: key.scope, place: key.place)
                    let page = try await runtime.store().archive(room, query: query, before: next.flatMap(Int64.init))
                    guard taskID == id, !Task.isCancelled else { return }
                    records = (more ? records : []) + page.items
                    next = page.next.map(String.init)
                }
                loaded = key
                return
            }
            if anchor == nil, key.term.isEmpty, key.date == nil, key.kind == "all", key.scope == "all",
               key.place == nil, !runtime.hasEarlier, runtime.connected, runtime.activeRoom?.id == room.id {
                loaded = key
                return
            }
            let path = "rooms/\(room.id)/messages/"
            if let anchor {
                let response: ChatContext = try await runtime.api.get(path + anchor + "/context/", query: ["before": "15", "after": "15"])
                guard taskID == id, !Task.isCancelled else { return }
                guard response.anchorId == anchor else { throw ChatFailure.stale }
                records = response.items
            } else {
                let response: ChatHistory
                let cursor = next
                if !key.term.isEmpty {
                    try await Task.sleep(for: .milliseconds(300))
                    response = try await runtime.api.searchMessages(roomId: room.id, q: key.term, day: key.date,
                        authorScope: key.scope, mediaOnly: key.kind == "media", locationOnly: key.kind == "location",
                        cursor: cursor, placeId: key.place)
                } else {
                    let fields: [String: String?] = ["author_scope": key.scope, "day": key.date, "place_id": key.place,
                        "media_only": key.kind == "media" ? "true" : nil,
                        "location_only": key.kind == "location" ? "true" : nil, "cursor": cursor]
                    response = try await runtime.api.get(path, query: fields)
                }
                guard taskID == id, !Task.isCancelled else { return }
                if let cursor, response.nextCursor == cursor { throw ChatFailure.protocolMismatch }
                var seen = Set<String>()
                records = ((more ? records : []) + Array(response.items.reversed())).filter { seen.insert($0.id).inserted }
                next = response.nextCursor
            }
            loaded = key
        } catch {
            if id == taskID && !Task.isCancelled {
                if runtime.isRevocation(error) || anchor != nil || key.offline { records = [] }
                failure = anchor == nil ? error.localizedDescription : L10n.ui("原消息已不可查看")
            }
        }
    }
}
