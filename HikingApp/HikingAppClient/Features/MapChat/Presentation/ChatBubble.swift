import SwiftUI
import MapKit

extension ChatMessage {
    var shortText: String {
        if kind == "withdrawn" || kind == "revoked" { return "消息已撤回" }
        if let body, !body.isEmpty { return body }
        if let sticker { return sticker.alt }
        if let pin { return "[位置] " + pin.label }
        if kind == "image" || kind == "image_text" { return "[图片]" }
        if kind == "team_pin" { return "位置已不可见" }
        return "此消息暂不可显示"
    }

    var statusLabel: String {
        switch identity {
        case "onsite": "现场"
        case "offsite": "场外"
        default: "位置未知"
        }
    }
}

struct ChatBubble: View {
    let room: ChatRoom
    let message: ChatMessage
    let grouped: Bool
    let inspect: (ChatAuthor) -> Void
    let reply: (ChatMessage) -> Void
    let report: (ChatMessage) -> Void
    let context: (String) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @State private var notice: String?

    private var state: String? { message.clientMessageId.flatMap { runtime.pending[$0] } }
    private var path: String { "rooms/\(room.id)/messages/\(message.id)/" }
    private var stranger: Bool { room.chatIsStranger }
    private var canReact: Bool { room.chatAllowsReaction }
    private let reactions = ["like": "👍", "heart": "❤️", "thanks": "🙏"]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if message.mine { Spacer(minLength: 32) }
            else if let author = message.author {
                if grouped { Color.clear.frame(width: 36, height: 1) }
                else {
                    Button { inspect(author) } label: {
                        ChatPortrait(name: author.name, url: author.avatarUrl, size: 36)
                    }.buttonStyle(.plain)
                }
            }
            VStack(alignment: message.mine ? .trailing : .leading, spacing: 5) {
                if !grouped {
                    HStack(spacing: 6) {
                        if !message.mine { Text(message.author?.name ?? "用户").lineLimit(1) }
                        if room.type == "destination" {
                            Text(message.statusLabel)
                                .foregroundStyle(message.identity == "onsite" ? Color.teal : .secondary)
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                content
                    .padding(10)
                    .background(message.mine ? Color.teal.opacity(0.19) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: .rect(cornerRadius: 16))
                    .contextMenu { actions }
                if let items = message.reactions, !items.isEmpty {
                    HStack {
                        ForEach(items, id: \.key) { item in
                            Button("\(reactions[item.key] ?? item.key) \(item.count)") { react(item.key) }
                                .font(.caption).padding(5)
                                .background(.teal.opacity(item.mine ? 0.20 : 0.05), in: .capsule)
                                .disabled(!canReact)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Text(ChatDate.display(state == nil ? message.publishedAt : message.submittedAt))
                    switch state {
                    case "failed":
                        Button("发送失败，重试") { run { try await runtime.retry(message) } }.tint(.red)
                    case "uploading":
                        if let id = message.clientMessageId, let progress = runtime.uploadProgress[id] {
                            Text("上传 " + progress.formatted(.percent.precision(.fractionLength(0))))
                        } else { Text("上传中") }
                    case "pending": Text("等待审核")
                    case "cancel_requested": Text("取消中")
                    case "sending": Text("发送中")
                    default: EmptyView()
                    }
                }.font(.caption2).foregroundStyle(.secondary)
            }
            if !message.mine { Spacer(minLength: 24) }
        }
        .chatNotice($notice)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = message.replyTo {
                Button { context(quote.id) } label: {
                    Label(quote.available ? (quote.excerpt ?? "查看原消息") : "原消息不可用",
                          systemImage: "arrowshape.turn.up.left").lineLimit(2)
                }.font(.caption).disabled(!quote.available)
            }
            if let topic = message.topic { Label(topic.name, systemImage: "mappin").font(.caption) }
            if let media = message.media, state == nil {
                ChatImage(attachment: media, hiddenInitially: stranger && !message.mine).id(media.id)
            }
            if let pin = message.pin, room.type == "team" {
                let coordinate = CLLocationCoordinate2D(latitude: pin.point.lat, longitude: pin.point.lon)
                VStack(alignment: .leading) {
                    Map(initialPosition: .region(MKCoordinateRegion(center: coordinate,
                         latitudinalMeters: 1000, longitudinalMeters: 1000)), interactionModes: []) {
                        Marker(pin.label, coordinate: coordinate)
                    }.frame(width: 192, height: 118).clipShape(.rect(cornerRadius: 10))
                    Label(pin.label, systemImage: "mappin.circle")
                    Text("静态位置 · " + ChatDate.display(pin.sampledAt)).font(.caption)
                }
            } else if message.body != nil || message.media == nil || state != nil {
                Text(message.shortText).fixedSize(horizontal: false, vertical: true)
            }
            if let location = message.location {
                Label(location.label, systemImage: "location").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if let body = message.body {
            Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = body }
        }
        if state != nil {
            if state != "cancel_requested" {
                Button("取消发送", role: .destructive) { run { try await runtime.cancel(message) } }
            }
        } else {
            if room.chatAllowsSend {
                Button("回复", systemImage: "arrowshape.turn.up.left") { reply(message) }
            }
            if canReact {
                Menu("表态", systemImage: "face.smiling") {
                    ForEach(["like", "heart", "thanks"], id: \.self) { key in
                        Button((message.reactions?.contains { $0.key == key && $0.mine } == true ? "取消 " : "")
                               + (reactions[key] ?? key)) { react(key) }
                    }
                }
            }
            if message.mine {
                if message.location != nil || message.pin != nil || (message.identity != nil && message.identity != "unknown") {
                    Button("移除位置", role: .destructive) {
                        run { let _: ChatAck = try await runtime.api.delete(path + "location/") }
                    }
                }
                Button("撤回", role: .destructive) { run { try await runtime.revoke(message) } }
            } else {
                Button("举报", role: .destructive) { report(message) }
            }
        }
    }

    private func react(_ key: String) {
        guard reactions[key] != nil else { return }
        let endpoint = path + "reactions/\(key)/"
        run {
            if message.reactions?.contains(where: { $0.key == key && $0.mine }) == true {
                let _: ChatAck = try await runtime.api.delete(endpoint)
            } else {
                let _: ChatAck = try await runtime.api.put(endpoint)
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { notice = error.localizedDescription }
        }
    }
}

struct ChatImage: View {
    let attachment: ChatAttachment
    let hiddenInitially: Bool
    @Environment(ChatRuntime.self) private var runtime
    @State private var expanded = false
    @State private var failed = false
    @State private var image: UIImage?
    @State private var attempt = 0
    @State private var fullScreen = false

    var body: some View {
        if hiddenInitially && !expanded {
            Button("查看陌生人图片", systemImage: "eye.slash") { expanded = true }
        } else {
            Group {
                if let image {
                    Button { fullScreen = true } label: {
                        Image(uiImage: image).resizable().scaledToFit()
                    }.buttonStyle(.plain)
                } else if failed {
                    Button("重新加载图片", systemImage: "arrow.clockwise") { attempt += 1 }
                } else { ProgressView() }
            }
            .frame(width: 186, height: max(80, min(245, 186 * CGFloat(attachment.height) / CGFloat(max(attachment.width, 1)))))
            .clipShape(.rect(cornerRadius: 9))
            .task(id: attempt) {
                failed = false
                do { image = try await download("thumb") }
                catch { failed = !Task.isCancelled }
            }
            .sheet(isPresented: $fullScreen) {
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        if let image { Image(uiImage: image).resizable().scaledToFit() }
                    }
                    .toolbar { Button("关闭") { fullScreen = false } }
                    .task {
                        if let display = try? await download("display") { image = display }
                    }
                }
            }
        }
    }

    private func download(_ variant: String) async throws -> UIImage {
        let epoch = runtime.generation
        let link: ChatLink
        if variant == "thumb" {
            link = try await runtime.thumbnails.link(for: attachment.id, api: runtime.api)
        } else {
            link = try await runtime.api.post("media/\(attachment.id)/access/", body: ChatGetLinkBody(variant: variant))
        }
        try Task.checkCancellation()
        guard epoch == runtime.generation else { throw ChatFailure.stale }
        guard link.available, let raw = link.url, let url = URL(string: raw), url.scheme == "https",
              link.mediaId == attachment.id else { throw ChatFailure.permission }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.data(from: url)
        try Task.checkCancellation()
        guard epoch == runtime.generation, (response as? HTTPURLResponse)?.statusCode == 200, let result = UIImage(data: bytes)
        else { throw ChatFailure.image }
        return result
    }
}
