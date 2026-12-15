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

    var hasKnownIdentity: Bool { identity == "onsite" || identity == "offsite" }

    var statusLabel: String {
        switch identity {
        case "onsite": "现场"
        case "offsite": "场外"
        default: "位置未知"
        }
    }
}

/// Colours shared by the expanded conversation and both map and list composers.
/// Light values follow the location chat prototype. Dark mode preserves contrast.
enum ChatConversationPalette {
    private static func tone(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let paper = tone(0xffffff, 0x1c2922)
    static let canvas = tone(0xf0f4ee, 0x101914)
    static let sent = tone(0xc2efad, 0x254f38)
    static let ink = tone(0x152e25, 0xe7f3ec)
    static let sender = tone(0x647669, 0xabc0b1)
    static let muted = tone(0x687970, 0xabbfb2)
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
    @Environment(OutingConversation.self) private var pair: OutingConversation?
    @State private var notice: String?

    private var state: String? { message.clientMessageId.flatMap { runtime.pending[$0] } }
    private var path: String { "rooms/\(room.id)/messages/\(message.id)/" }
    private var stranger: Bool { room.chatIsStranger }
    private var canReact: Bool { room.chatAllowsReaction }
    private let reactions = ["like": "👍", "heart": "❤️", "thanks": "🙏"]

    @ScaledMetric(relativeTo: .subheadline) private var textSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var senderSize: CGFloat = 13

    private var isLive: Bool { room.type == "destination" }
    private var sentLive: Bool { isLive && message.mine }
    private var onlyImage: Bool {
        isLive && message.media != nil && message.body == nil && message.replyTo == nil &&
            message.location == nil && message.topic == nil && state == nil
    }
    private var fill: Color {
        if onlyImage { return .clear }
        if isLive {
            return message.mine ? Color(red: 0.01, green: 0.45, blue: 0.24) : Color(uiColor: .secondarySystemBackground)
        }
        return message.mine ? ChatConversationPalette.sent : ChatConversationPalette.paper
    }

    private var shape: UnevenRoundedRectangle {
        if isLive {
            return UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16,
                                          bottomTrailingRadius: 16, topTrailingRadius: 16)
        }
        return UnevenRoundedRectangle(topLeadingRadius: message.mine ? 17 : 4,
                               bottomLeadingRadius: 17, bottomTrailingRadius: 17,
                               topTrailingRadius: message.mine ? 4 : 17, style: .circular)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if isLive && !message.mine { avatar }
            bubble
            if isLive && message.mine { avatar }
        }
        .padding(message.mine ? .leading : .trailing, isLive ? 8 : 20)
        .frame(maxWidth: .infinity, alignment: message.mine ? .trailing : .leading)
        .chatNotice($notice)
    }

    @ViewBuilder private var avatar: some View {
        if grouped {
            Color.clear.frame(width: 40, height: 1)
        } else if !message.mine, let author = message.author {
            Button { inspect(author) } label: {
                ChatPortrait(name: author.name, url: author.avatarUrl, size: 40, live: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看成员资料")
        } else {
            ChatPortrait(name: message.mine ? "我" : "徒步者", url: message.author?.avatarUrl, size: 40, live: true)
        }
    }

    private var bubble: some View {
        VStack(alignment: message.mine ? .trailing : .leading, spacing: 7) {
            if !grouped, message.mine, room.type == "destination", message.hasKnownIdentity {
                Text(message.statusLabel)
                    .font(.system(size: senderSize))
                    .foregroundStyle(ChatConversationPalette.sender)
            } else if !grouped, !message.mine, let author = message.author {
                Button { inspect(author) } label: {
                    HStack(spacing: 6) {
                        if !isLive { ChatPortrait(name: author.name, url: author.avatarUrl, size: 20) }
                        Text(author.name).lineLimit(1)
                        if room.type == "destination", message.hasKnownIdentity {
                            Text(" · ").accessibilityHidden(true)
                            Text(message.statusLabel)
                        }
                    }
                    .font(.system(size: senderSize))
                    .foregroundStyle(ChatConversationPalette.sender)
                    .frame(minHeight: 17)
                    .contentShape(Rectangle().inset(by: -5))
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看成员资料")
            }
            content
                .font(.system(size: textSize))
                .foregroundStyle(sentLive ? Color.white : ChatConversationPalette.ink)
                .padding(.horizontal, onlyImage ? 0 : 14)
                .padding(.vertical, onlyImage ? 0 : (isLive ? 9 : 13))
                .background(fill, in: shape)
                .contentShape(shape)
                .accessibilityHint(ChatDate.display(message.publishedAt))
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
            if let state {
                HStack(spacing: 6) {
                    Text(ChatDate.display(message.submittedAt))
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
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let quote = message.replyTo {
                Button { context(quote.id) } label: {
                    Label(quote.available ? (quote.excerpt ?? "查看原消息") : "原消息不可用",
                          systemImage: "arrowshape.turn.up.left").lineLimit(2)
                }.font(.caption).disabled(!quote.available)
            }
            if let topic = message.topic { Label(topic.name, systemImage: "mappin").font(.caption) }
            if let media = message.media, state == nil {
                ChatImage(attachment: media, hiddenInitially: stranger && !message.mine)
                    .id(media.id)
                    .padding(.horizontal, onlyImage ? 0 : -3)
            }
            if message.outing == true, let pair, let card = pair.data?.cards.first(where: { $0.id == message.id }) {
                OutingMessageCard(model: pair, card: card)
            } else if let pin = message.pin, room.type == "team" {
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
                Text(message.shortText)
                    .lineSpacing(textSize * 0.25)
                    .frame(minHeight: textSize * 1.5, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let location = message.location {
                Label(location.label, systemImage: "location").font(.caption)
                    .foregroundStyle(sentLive ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Text(ChatDate.display(message.publishedAt))
        if !message.mine, let author = message.author {
            Button("查看成员资料", systemImage: "person") { inspect(author) }
        }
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
                if message.outing != true { Button("撤回", role: .destructive) { run { try await runtime.revoke(message) } } }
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
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 237, height: 141)
                            .clipped()
                    }.buttonStyle(.plain).accessibilityLabel("查看图片")
                } else if failed {
                    Button("重新加载图片", systemImage: "arrow.clockwise") { attempt += 1 }
                } else { ProgressView() }
            }
            .frame(width: 237, height: 141)
            .background(ChatConversationPalette.canvas)
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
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
