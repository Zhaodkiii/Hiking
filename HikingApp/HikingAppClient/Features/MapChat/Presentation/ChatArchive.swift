import SwiftUI

struct ChatArchiveTarget: Identifiable {
    let anchor: String?
    var id: String { anchor ?? "archive" }
}

struct ChatArchive: View {
    let room: ChatRoom
    let anchor: String?
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var scope = "all"
    @State private var mediaOnly = false
    @State private var selectDate = false
    @State private var day = Date()
    @State private var place = ""
    @State private var pages = ChatPages<ChatMessage>()
    @State private var context: [ChatMessage] = []
    @State private var notice: String?

    private struct QueryKey: Equatable {
        let fields: [String: String?]
        let revision: Int
    }

    /// Filters page backward. The service returns each page in chronological order.
    private var records: [ChatMessage] {
        guard anchor == nil else { return context }
        return pages.items.sorted { (Int64($0.publishSeq) ?? 0) > (Int64($1.publishSeq) ?? 0) }
    }

    private var query: [String: String?] {
        var fields: [String: String?] = ["author_scope": scope]
        if mediaOnly { fields["media_only"] = "true" }
        if !place.isEmpty { fields["place_id"] = place }
        if selectDate {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: room.timezone) ?? .current
            formatter.dateFormat = "yyyy-MM-dd"
            fields["day"] = formatter.string(from: day)
        }
        return fields
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                List {
                    if anchor == nil {
                        DisclosureGroup("筛选记录") {
                            Picker("范围", selection: $scope) {
                                Text("全部").tag("all")
                                Text("我发送的").tag("mine")
                                Text("回复我的").tag("replies")
                            }
                            Toggle("只看图片", isOn: $mediaOnly)
                            Toggle("按日期筛选", isOn: $selectDate)
                            if selectDate {
                                DatePicker("日期", selection: $day, displayedComponents: .date)
                                    .environment(\.timeZone, TimeZone(identifier: room.timezone) ?? .current)
                            }
                            if let places = room.places, !places.isEmpty {
                                Picker("提到地点", selection: $place) {
                                    Text("全部").tag("")
                                    ForEach(places) { Text($0.name).tag($0.id) }
                                }
                            }
                        }
                    }
                    ForEach(records) { message in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(message.author?.name ?? "用户")
                                Spacer()
                                Text(ChatDate.display(message.publishedAt))
                            }.font(.caption).foregroundStyle(.secondary)
                            if let media = message.media {
                                ChatImage(attachment: media, hiddenInitially: room.chatIsStranger && !message.mine)
                                    .id(media.id)
                            }
                            if message.media == nil || message.body != nil { Text(message.shortText) }
                            if let location = message.location { Text(location.label).font(.footnote) }
                        }
                        .id(message.id)
                        .listRowBackground(message.id == anchor ? Color.teal.opacity(0.15) : Color.clear)
                    }
                    if anchor == nil {
                        ChatPageFooter(pages: pages, reload: load)
                        if pages.items.isEmpty && !pages.loading && pages.errorMessage == nil {
                            Text("暂无匹配记录").foregroundStyle(.secondary)
                        }
                    }
                }
                .task(id: QueryKey(fields: query, revision: runtime.archiveRevision)) {
                    // Keep browsing stable on publication. Discard snapshots on removals,
                    // edits or a filter change, even when the original is outside the live page.
                    context = []
                    pages = ChatPages<ChatMessage>()
                    await load(false)
                    guard !Task.isCancelled else { return }
                    if let anchor { reader.scrollTo(anchor, anchor: .center) }
                }
            }
            .navigationTitle(anchor == nil ? "聊天记录" : "原消息上下文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
            .chatNotice($notice)
        }
    }

    private func load(_ more: Bool) async {
        let path = "rooms/\(room.id)/messages/"
        if let anchor {
            do {
                let response: ChatContext = try await runtime.api.get(path + anchor + "/context/")
                try Task.checkCancellation()
                context = response.items
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
        } else {
            await pages.load(runtime.api, path, query: query, more: more)
        }
    }
}
