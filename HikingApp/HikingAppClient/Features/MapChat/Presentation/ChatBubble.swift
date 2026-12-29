import SwiftUI
import MapKit

extension ChatMessage {
    var shortText: String {
        if kind == "withdrawn" || kind == "revoked" { return L10n.ui("消息已撤回") }
        if let body, !body.isEmpty { return body }
        if let sticker { return sticker.alt }
        if let pin { return L10n.ui("[位置] ") + pin.label }
        if kind == "album" { return L10n.ui("[图片] {1} 张", "\(attachments?.count ?? 0)") }
        if let card { return card.title }
        if let resource { return resource.title ?? L10n.ui("分享的内容") }
        if kind == "image" || kind == "image_text" { return L10n.ui("[图片]") }
        if kind == "team_pin" { return L10n.ui("位置已不可见") }
        return L10n.ui("此消息暂不可显示")
    }

    var hasKnownIdentity: Bool { identity == "onsite" || identity == "offsite" }

    var statusLabel: String {
        switch identity {
        case "onsite": L10n.ui("现场")
        case "offsite": L10n.ui("场外")
        default: L10n.ui("位置未知")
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
    @State private var tool: ChatTool?
    @State private var offset: CGFloat = 0
    @State private var armed = false
    let room: ChatRoom
    let message: ChatMessage
    let grouped: Bool
    let inspect: (ChatAuthor) -> Void
    let reply: (ChatMessage) -> Void
    let report: (ChatMessage) -> Void
    let context: (String) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(OutingConversation.self) private var pair: OutingConversation?
    @Environment(\.appFeedback) private var feedback

    private var state: String? {
        if let id = message.clientMessageId, let state = runtime.pending[id] { return state }
        if message.mine, message.publishSeq == "0", message.media != nil { return "preparing" }
        return message.mine && message.publishSeq == "0" && message.kind == "text" ? "sending" : nil
    }
    private var path: String { "rooms/\(room.id)/messages/\(message.id)/" }
    private var stranger: Bool { room.chatIsStranger }
    private var canReact: Bool { room.chatAllowsReaction }
    private let reactions = ["like": "👍", "heart": "❤️", "thanks": "🙏", "laugh": "😄", "check": "✅"]

    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var senderSize: CGFloat = 13

    @Environment(\.dynamicTypeSize) private var typeSize
    private var sentLive: Bool { message.mine }
    private var onlyImage: Bool {
        message.media != nil && message.body == nil && message.replyTo == nil &&
            message.location == nil && message.topic == nil
    }
    private var fill: Color {
        if onlyImage { return .clear }
        return message.mine ? Color(uiColor: .systemBlue) : Color(uiColor: .secondarySystemBackground)
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 19, style: .continuous) }

    @ViewBuilder var body: some View {
        if ["revoked", "withdrawn"].contains(message.kind) {
            Text(message.mine ? L10n.ui("你撤回了一条消息") : L10n.ui("消息已撤回"))
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        } else {
            HStack(alignment: .top, spacing: 8) {
                if !message.mine { avatar }
                bubble
            }
            .padding(message.mine ? .leading : .trailing, typeSize.isAccessibilitySize ? (message.mine ? 24 : 4) : message.mine ? 76 : 34)
            .frame(maxWidth: .infinity, alignment: message.mine ? .trailing : .leading)
            .sheet(item: $tool) { item in ChatToolView(tool: item, room: room) }
        }
    }

    @ViewBuilder private var avatar: some View {
        if grouped {
            Color.clear.frame(width: 36, height: 1)
        } else if !message.mine, let author = message.author {
            Button { inspect(author) } label: {
                ChatPortrait(name: author.name, url: author.avatarUrl, size: 36, live: true, look: author.avatarLook)
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.ui("查看个人主页"))
            .contextMenu { mentionButton(author) }
        } else {
            ChatPortrait(name: message.mine ? L10n.ui("我") : L10n.ui("徒步者"), url: message.author?.avatarUrl, size: 36, live: true, look: message.author?.avatarLook)
        }
    }

    private var bubble: some View {
        VStack(alignment: message.mine ? .trailing : .leading, spacing: 7) {
            if !grouped, message.mine, room.type == "destination", message.hasKnownIdentity {
                Text(message.statusLabel)
                    .font(.system(size: senderSize))
                    .foregroundStyle(ChatConversationPalette.sender)
            } else if !grouped, !message.mine, room.type != "direct", let author = message.author {
                Button { inspect(author) } label: {
                    HStack(spacing: 6) {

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
                .accessibilityHint(L10n.ui("查看个人主页"))
            }
            content
                .font(.system(size: textSize))
                .foregroundStyle(sentLive ? Color.white : ChatConversationPalette.ink)
                .padding(.horizontal, onlyImage ? 0 : 14)
                .padding(.vertical, onlyImage ? 0 : 10)
                .background(fill, in: shape)
                .contentShape(shape)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(message.mine ? L10n.ui("我") : message.author?.name ?? L10n.ui("徒友"))
                .accessibilityValue(ChatDate.display(message.publishedAt))
                .contextMenu { actions }
                .offset(x: -offset)
                .gesture(ChatReplyPan(enabled: state == nil && room.chatAllowsSend) { distance in
                    offset = distance
                    if distance >= 60, !armed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                    armed = distance >= 60
                } finish: { shouldReply in
                    if shouldReply, state == nil, room.chatAllowsSend { reply(message) }
                    armed = false
                    withAnimation(.snappy) { offset = 0 }
                })
                .background(alignment: .trailing) {
                    if offset > 0 { Image(systemName: "arrowshape.turn.up.left.fill").opacity(offset / 82) }
                }
                .overlay(alignment: .leading) {
                    if message.mine, message.kind == "text", state == "sending" || state == "pending" {
                        ChatDeliveryIndicator().offset(x: -28)
                    }
                }
            if let items = message.reactions, !items.isEmpty {
                HStack {
                    ForEach(items, id: \.key) { item in
                        Button("\(reactions[item.key] ?? item.key) \(item.count)") { tool = ChatTool("查看回应", message: message) }
                            .font(.caption).padding(5)
                            .background(.teal.opacity(item.mine ? 0.20 : 0.05), in: .capsule)
                            .accessibilityAddTraits(item.mine ? .isSelected : [])
                            .accessibilityHint(L10n.ui("查看回应成员"))
                            .contextMenu {
                                if canReact { Button(item.mine ? L10n.ui("取消回应") : L10n.ui("添加回应")) { react(item.key) } }
                            }
                    }
                }
            }
            if let state, message.media == nil || ["rejected", "cancel_requested"].contains(state),
               message.kind != "text" || !["sending", "pending"].contains(state) {
                HStack(spacing: 6) {
                    Text(ChatDate.display(message.submittedAt))
                    switch state {
                    case "failed":
                        Button(L10n.ui("发送失败，重试")) { run { try await runtime.retry(message) } }.tint(.red)
                    case "pending": Text(L10n.ui("发送中"))
                    case "rejected": Text(L10n.ui("图片发送失败"))
                    case "cancel_requested": Text(L10n.ui("取消中"))
                    case "sending": Text(L10n.ui("发送中"))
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
                    HStack {
                        Capsule().frame(width: 3)
                        Text(quote.available ? (quote.excerpt ?? L10n.ui("查看原消息")) : L10n.ui("原消息不可用")).lineLimit(2)
                    }.fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(message.mine ? Color.white : Color.blue)
                }.font(.caption).disabled(!quote.available)
            }
            if let topic = message.topic { Label(topic.name, systemImage: "mappin").font(.caption) }
            if let images = message.attachments, images.count > 1, state == nil || message.publishSeq == "0" {
                ChatAlbumBubble(message: message, images: images)
            } else if let media = message.media, state == nil || message.publishSeq == "0" {
                ChatImage(attachment: media, hiddenInitially: stranger && !message.mine, message: message)
                    .id(message.liveKey)
                    .padding(.horizontal, onlyImage ? 0 : -3)
            } else if state != nil, message.mine, let preview = runtime.imagePreview(for: message) {
                let size = ChatPhotoLayout.size(width: preview.size.width, height: preview.size.height)
                ChatTimelinePhoto(image: preview, identity: message.liveKey)
                    .frame(width: size.width, height: size.height)
                    .clipShape(.rect(cornerRadius: 7))
            }
            if message.outing == true, let pair, let card = pair.data?.cards.first(where: { $0.id == message.id }) {
                OutingMessageCard(model: pair, card: card)
            } else if let pin = message.pin, room.type == "team" {
                let coordinate = pin.point.mapCoordinate
                VStack(alignment: .leading) {
                    Map(initialPosition: .region(MKCoordinateRegion(center: coordinate,
                         latitudinalMeters: 1000, longitudinalMeters: 1000)), interactionModes: []) {
                        Marker(pin.label, coordinate: coordinate)
                    }.frame(width: 192, height: 118).clipShape(.rect(cornerRadius: 10))
                    Button {
                        guard runtime.messages.contains(where: { $0.id == message.id && $0.pin == pin }) else { return }
                        UIPasteboard.general.setItems([["public.utf8-plain-text":pin.label]], options: [.localOnly:true, .expirationDate:Date().addingTimeInterval(120)])
                        feedback.success(L10n.ui("已复制位置名称"), source: "chat.message")
                    } label: { Label(pin.label, systemImage: "mappin.circle") }.buttonStyle(.plain)
                    Text(L10n.ui("静态位置 · ") + ChatDate.display(pin.sampledAt)).font(.caption)
                }
            } else if let card = message.card {
                Button { tool = ChatTool(card.name, card: card) } label: {
                    Label(card.title, systemImage: card.kind == "rally" ? "flag" : card.kind == "notice" ? "megaphone" : "checklist")
                }.buttonStyle(.plain)
            } else if message.resource?.unavailable == true {
                Label(L10n.ui("内容已不可用"), systemImage: "lock")
            } else if let resource = message.resource {
                Button { tool = ChatTool("查看分享", resource: resource) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(resource.title ?? L10n.ui("查看详情"), systemImage: resource.type == "plan" ? "calendar" : "map")
                            .font(.headline)
                        if let distance = resource.distanceM {
                            HStack {
                                Text(String(format: L10n.ui("%.1f 公里"), distance / 1000))
                                if let ascent = resource.ascentM { Text(L10n.ui("爬升 {1} 米", "\(Int(ascent))")) }
                            }.font(.subheadline)
                        }
                        if let starts = resource.startsAt {
                            Text(ChatDate.display(starts)).font(.subheadline)
                        }
                        if let remaining = resource.seatsRemaining {
                            Text(remaining == 0 ? L10n.ui("已满员") : L10n.ui("剩余 {1} 个名额", "\(remaining)")).font(.caption.bold())
                        }
                        Label(L10n.ui("查看详情"), systemImage: "chevron.right").font(.caption)
                    }
                }.buttonStyle(.plain)
            } else if message.body != nil || (message.media == nil && runtime.imagePreview(for: message) == nil) {
                Text(message.shortText)
                    .lineSpacing(textSize * 0.10)
                    .frame(minHeight: textSize * 1.2, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let location = message.location {
                Label(location.label, systemImage: "location").font(.caption)
                    .foregroundStyle(sentLive ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
    }

    @ViewBuilder private func mentionButton(_ author: ChatAuthor) -> some View {
        if room.type != "direct" && room.chatAllowsSend {
            Button(L10n.ui("提到这位成员"),systemImage:"at") { runtime.mentionTarget = author }
        }
    }
    @ViewBuilder private var actions: some View {
        Text(ChatDate.display(message.publishedAt))
        if !message.mine, let author = message.author {
            Button(L10n.ui("查看个人主页"), systemImage: "person") { inspect(author) }
            mentionButton(author)
        }
        if let body = message.body {
            Button(L10n.ui("复制"), systemImage: "doc.on.doc") { UIPasteboard.general.string = body }
        }
        if state != nil {
            if state == "failed", message.kind == "text", let body = message.body,
               runtime.draft(for: room.id).isEmpty {
                Button(L10n.ui("复制到草稿"), systemImage: "square.and.pencil") {
                    guard runtime.draft(for: room.id).isEmpty else { return }
                    runtime.saveDraft(body, for: room.id)
                }
            }
            if state == "preparing", let id = message.clientMessageId, let cancel = runtime.cancelPreparation[id] {
                Button(L10n.ui("取消发送"), role: .destructive) { cancel() }
            }
            if state != "cancel_requested", let id = message.clientMessageId, runtime.pending[id] != nil {
                Button(L10n.ui("取消发送"), role: .destructive) { run { try await runtime.cancel(message) } }
            }
        } else {
            if room.chatAllowsSend {
                Button(L10n.ui("回复"), systemImage: "arrowshape.turn.up.left") { reply(message) }
            }
            Button(L10n.ui("收藏"), systemImage: "star") { run { try await runtime.saveMessages([message], room: room) } }
            Button(L10n.ui("多选"), systemImage: "checkmark.circle") { tool = ChatTool("多选", message: message) }
            Button(L10n.ui("转发"), systemImage: "arrowshape.turn.up.right") { tool = ChatTool("转发", message: message) }
            Button(L10n.ui("仅对我隐藏"), systemImage: "eye.slash", role: .destructive) { tool = ChatTool("隐藏", message: message) }
            if canReact {
                Button(L10n.ui("查看回应"), systemImage: "person.2") { tool = ChatTool("查看回应", message: message) }
                Menu(L10n.ui("表态"), systemImage: "face.smiling") {
                    ForEach(["like", "heart", "thanks", "laugh", "check"], id: \.self) { key in
                        Button((message.reactions?.contains { $0.key == key && $0.mine } == true ? L10n.ui("取消 ") : "")
                               + (reactions[key] ?? key)) { react(key) }
                    }
                }
            }
            if message.mine {
                if message.location != nil || message.pin != nil || (message.identity != nil && message.identity != "unknown") {
                    Button(L10n.ui("移除位置"), role: .destructive) {
                        run { let _: ChatAck = try await runtime.api.delete(path + "location/") }
                    }
                }
                if message.outing != true { Button(L10n.ui("撤回"), role: .destructive) { run { try await runtime.revoke(message) } } }
            } else {
                Button(L10n.ui("举报"), role: .destructive) { report(message) }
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
            catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.message") } }
        }
    }
}

/// Fast receipts show no flash. Slow sends use the existing leading gutter,
/// so completion never takes a line of height away from the conversation.
private struct ChatDeliveryIndicator: View {
    @State private var visible = false
    var body: some View {
        ProgressView().controlSize(.small)
            .accessibilityLabel(L10n.ui("发送中"))
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(false)
            .task {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                visible = true
            }
    }
}
