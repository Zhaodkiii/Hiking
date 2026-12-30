import SwiftUI

/// All three map entry points bind drafts to the room that owns the visible composer.
struct MapMessageBar: View {
    let room: ChatRoom
    let session: ConversationSession
    @Binding var mention: String?
    @Binding var composing: Bool
    @Binding var showDanmaku: Bool
    let open: () -> Void
    var activity: HikingMapActivity = .live
    var inputOpen = true
    var openingChat = false
    var sent: () -> Void = {}
    @Environment(ChatRuntime.self) private var runtime

    private var reply: Binding<ChatMessage?> {
        Binding(get: { session.draftReply?.roomId == room.id ? session.draftReply : nil },
                set: { if $0 == nil || $0?.roomId == room.id { session.draftReply = $0 } })
    }

    var body: some View {
        let controls = LiveMapChatControls(showDanmaku: $showDanmaku, composing: $composing,
            roomID: room.id, open: open, recording: activity == .recording, openingChat: openingChat)
        let offline = activity == .live && room.team == nil && runtime.offline
        if !room.chatAllowsSend || offline {
            HStack {
                Text(offline ? L10n.ui("连接后可发送消息") : room.chatRestriction)
                    .frame(maxWidth: .infinity, minHeight: 44).glassEffect()
                controls
            }.padding(.horizontal)
        } else if inputOpen {
            ChatComposer(room: room, sharing: session.sharing, reply: reply, mention: $mention,
                         mapControls: controls) {
                composing = false
                sent()
            }
        }
    }
}

/// Compact map-only controls. Keep the composer, delivery queue and read cursor
/// shared with the full conversation instead of opening a second chat client.
struct LiveMapChatControls: View {
    @Binding var showDanmaku: Bool
    @Binding var composing: Bool
    let roomID: String
    let open: () -> Void
    var recording = false
    var openingChat = false
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let unread = runtime.liveUnread(in: roomID)
        HStack(spacing: 10) {
            Button { showDanmaku.toggle() } label: {
                Text(L10n.ui("弹")).font(.title3.weight(.bold))
                    .foregroundStyle(showDanmaku ? accent : Color.secondary)
                    .frame(width: 46, height: 46)
                    .background(showDanmaku ? accent.opacity(0.15) : Color.clear, in: Circle())
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel(showDanmaku ? L10n.ui("隐藏弹幕") : L10n.ui("显示弹幕"))
            .accessibilityValue(showDanmaku ? L10n.ui("已开启") : L10n.ui("已关闭"))
            .accessibilityIdentifier("chat.toggleComments")
            .sensoryFeedback(.selection, trigger: showDanmaku)
            Button(action: open) {
                Image(systemName: "bubble.left")
                    .font(.title3.weight(.medium))
                    .frame(width: 46, height: 46)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().stroke(.primary.opacity(0.09), lineWidth: 0.7))
            }
            .accessibilityLabel(L10n.ui("打开群聊"))
            .accessibilityValue(unread > 0 ? L10n.ui("{1} 条未读消息", "\(unread)") : L10n.ui("无未读消息"))
            .accessibilityIdentifier("chat.toggleMap")
        }
        .buttonStyle(.plain)
        // Keep the badge outside the button and its material. Rendering it
        // inside an interactive glass label clips its lower-left edge on iOS.
        .overlay(alignment: .topTrailing) {
            if unread > 0 {
                Text(unread > 99 ? "99+" : String(unread))
                    .font(.caption2.bold().monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(.red, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.9), lineWidth: 1))
                    .offset(x: 4, y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var accent: Color {
        scheme == .dark ? .mint : Color(red: 0.015, green: 0.37, blue: 0.18)
    }
}

extension ChatMessage {
    nonisolated var liveKey: String {
        if mine, let clientMessageId { return "client-" + clientMessageId }
        return id
    }

    nonisolated var liveSequence: Int64 { Int64(publishSeq) ?? 0 }
}

/// The runtime already owns the full conversation. Hold its current 50-row
/// window still while reviewing, applying edits/retractions but not appends.
nonisolated struct LiveCommentFeed {
    private(set) var rows: [ChatMessage] = []
    private(set) var reviewing = false
    private var highWater: Int64 = 0
    private var knownMine = Set<String>()
    private var arrived = [String: Int64]()
    private var initialized = false
    var newCount: Int { arrived.count }

    mutating func pause() { reviewing = true }

    mutating func latest() {
        reviewing = false
        arrived.removeAll()
    }

    mutating func refresh(_ messages: [ChatMessage], room: String) {
        let all = messages.filter { $0.roomId == room }
        var order: [String] = []
        var unique: [String: ChatMessage] = [:]
        for item in all {
            let key = item.liveKey
            if let previous = unique[key] {
                // A late local echo must never replace an approved row.
                if previous.liveSequence > 0 && item.liveSequence == 0 { continue }
                if previous.id == item.id && previous.version > item.version { continue }
            } else { order.append(key) }
            unique[key] = item
        }
        let current = order.compactMap { unique[$0] }
            .filter { $0.kind != "withdrawn" && $0.kind != "revoked" }
            .sorted { lhs, rhs in
                let a = lhs.liveSequence, b = rhs.liveSequence
                return (a == 0 ? Int64.max : a) < (b == 0 ? Int64.max : b)
            }
        let mine = Set(current.filter(\.mine).map(\.liveKey))
        if initialized, current.contains(where: {
            $0.mine && !knownMine.contains($0.liveKey) && ($0.liveSequence == 0 || $0.liveSequence > highWater)
        }) { latest() }
        if reviewing {
            let indexed = Dictionary(uniqueKeysWithValues: current.map { ($0.liveKey, $0) })
            let earliest = all.lazy.map(\.liveSequence).filter { $0 > 0 }.min() ?? 0
            arrived = arrived.filter { indexed[$0.key] != nil || $0.value < earliest }
            for item in current where !item.mine && item.liveSequence > highWater {
                arrived[item.liveKey] = item.liveSequence
            }
            rows = rows.compactMap { indexed[$0.liveKey] }
            // A long burst may evict the entire window from the runtime.
            // Use the nearest available rows; never retain evicted media.
            if rows.isEmpty { rows = Array(current.prefix(50)) }
        }
        if !reviewing { rows = Array(current.suffix(50)) }
        highWater = max(highWater, all.map(\.liveSequence).max() ?? 0)
        knownMine = mine
        initialized = true
    }
}

// Measure the padded bubbles, not individual buttons. One continuous strip
// owns drags, including the gaps between rows, while the map stays usable on the right.
private nonisolated struct CommentFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct CommentHitMask: ViewModifier {
    @State private var frames: [CGRect] = []

    nonisolated static func hitRect(in viewport: CGRect, frames: [CGRect]) -> CGRect {
        guard let right = frames.lazy.filter({ $0.intersects(viewport) }).map(\.maxX).max() else {
            return .zero
        }
        return CGRect(x: viewport.minX, y: viewport.minY,
                      width: min(viewport.maxX, right + 8) - viewport.minX, height: viewport.height)
    }

    private nonisolated struct ScrollStrip: Shape {
        let frames: [CGRect]

        func path(in rect: CGRect) -> Path {
            Path(CommentHitMask.hitRect(in: rect, frames: frames))
        }
    }

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(CommentFrames.self) { frames = $0 }
            .contentShape(.interaction, ScrollStrip(frames: frames))
    }
}

struct LiveMapComments: View {
    let enabled: Bool
    let open: () -> Void
    var inset: CGFloat = 16
    let session: ConversationSession
    var suspended = false
    var recording: HikingRecordingSession?
    var heightLimit: CGFloat = .infinity
    let inspect: (ChatAuthor) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @AccessibilityFocusState private var reading: String?
    @State private var feed = LiveCommentFeed()
    @State private var active = false
    @State private var dragging = false
    @State private var contentHeight: CGFloat = 184
    @State private var dirty = false
    @State private var scroll = ScrollPosition(edge: .bottom)

    @Environment(\.recordingMapPresented) private var covered
    private var running: Bool { !covered && enabled && active && !suspended && phase == .active && !session.viewingImage }
    private var height: CGFloat {
        let maximum: CGFloat = vertical == .compact ? 72 : typeSize.isAccessibilitySize ? 104 : 184
        return min(maximum, contentHeight, heightLimit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if enabled && !feed.rows.isEmpty {
                list
                    .frame(height: height)
                    .frame(height: suspended ? 0 : nil, alignment: .bottom)
                    .opacity(suspended ? 0 : 1)
                    .allowsHitTesting(!suspended)
                    .accessibilityHidden(suspended)
                    .containerRelativeFrame(.horizontal) { length, _ in min(420, length * 0.76) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, inset)
                    .environment(\.chatImageSession, session)
                    .environment(\.chatImageRecording, recording)
                    .environment(\.chatImageSharing, session.sharing)
            }
        }
        .onAppear { active = true }
        .onDisappear { active = false }
        .onChange(of: enabled) { if !enabled { feed = LiveCommentFeed() } }
        .onChange(of: running, initial: true) { if running { update(animated: false) } }
        .onChange(of: runtime.transcript) {
            if running { dirty = true }
        }
        .onChange(of: runtime.activeRoom?.id) {
            feed = LiveCommentFeed()
            if running { update(animated: false) }
        }
        .task(id: dirty && running) {
            guard dirty, running else { return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, running else { return }
            update(animated: !reduceMotion && !feed.reviewing)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(feed.rows, id: \.liveKey) { message in
                        LiveCommentRow(message: message, inspect: inspect, show: {
                            session.focusMessage = message
                            open()
                        }, scrollable: true)
                        .accessibilityFocused($reading, equals: message.liveKey)
                        .transition(reduceMotion ? .identity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                                          removal: .opacity))
                    }
                }
                .padding(.top, recording == nil ? 12 : 4)
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .modifier(CommentHitMask())
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(feed.reviewing ? nil : .bottom, for: .sizeChanges)
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, value in
                if value > 0 { contentHeight = value }
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    dragging = true
                    feed.pause()
                } else if phase == .idle && dragging {
                    dragging = false
                    let geometry = context.geometry
                    if geometry.contentSize.height - geometry.visibleRect.maxY <= 24 { latest() }
                }
            }
            .onChange(of: reading) { _, key in
                if let key, key != feed.rows.last?.liveKey { feed.pause() }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                         .init(color: .black, location: min(1, (recording == nil ? 24 : 8) / max(1, height)))],
                                  startPoint: .top, endPoint: .bottom))
            .accessibilityIdentifier("chat.liveComments")
            if feed.reviewing && feed.newCount > 0 {
                Button(action: latest) {
                    Label(L10n.ui("{1} 条新消息", "\(feed.newCount > 99 ? "99+" : String(feed.newCount))"), systemImage: "arrow.down")
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(red: 0.01, green: 0.36, blue: 0.21), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.liveLatest")
            }
        }
    }

    private func update(animated: Bool) {
        dirty = false
        guard let id = runtime.activeRoom?.id else { feed = LiveCommentFeed(); return }
        let oldLast = feed.rows.last?.liveKey
        withAnimation(animated ? .smooth(duration: 0.24) : nil) {
            feed.refresh(runtime.transcript, room: id)
            if !feed.reviewing && oldLast != feed.rows.last?.liveKey { scroll.scrollTo(edge: .bottom) }
        }
    }

    private func latest() {
        feed.latest()
        update(animated: !reduceMotion)
        scroll.scrollTo(edge: .bottom)
    }
}

struct LiveCommentRow: View {
    let message: ChatMessage
    let inspect: (ChatAuthor) -> Void
    let show: () -> Void
    var scrollable = false
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var typeSize

    private var name: String { message.mine ? L10n.ui("我") : (message.author?.name ?? L10n.ui("徒步者")) }
    private var state: String? { message.clientMessageId.flatMap { runtime.pending[$0] } }
    private var caption: String {
        let hasImage = message.kind == "image" || message.kind == "image_text"
        if hasImage && message.body == nil { return "" }
        return "：" + message.shortText
    }
    private var progress: String? {
        switch state {
        case "failed": L10n.ui("发送失败，重试")
        case "rejected": L10n.ui("图片发送失败")
        case "pending": L10n.ui("发送中")
        case "cancel_requested": L10n.ui("取消中")
        case nil: nil
        default: L10n.ui("发送中")
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                if let author = message.author, !message.mine { inspect(author) }
                else { show() }
            } label: {
                ChatPortrait(name: name, url: message.author?.avatarUrl, size: 20, live: true, look: message.author?.avatarLook)
                    .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 0.7))
                    .contentShape(Circle().inset(by: scrollable ? 0 : -12))
            }
            .accessibilityLabel(message.mine ? L10n.ui("我的消息") : L10n.ui("查看{1}的资料", "\(name)"))
            Button(action: show) {
                VStack(alignment: .leading, spacing: 2) {
                    let identity = message.identity == "offsite" ? L10n.ui(" · 场外") : ""
                    let sender = Text(name + identity).foregroundStyle(Color(red: 0.58, green: 0.98, blue: 0.74)).fontWeight(.semibold)
                    Text("\(sender)\(caption)").lineLimit(typeSize.isAccessibilitySize ? 1 : 2).multilineTextAlignment(.leading)
                    if let progress, message.media == nil || state == "rejected" || state == "cancel_requested" { Text(progress).font(.caption.bold()).foregroundStyle(.yellow) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle().inset(by: scrollable ? 0 : -8))
            }
            .accessibilityHint(L10n.ui("在群聊中定位此消息"))
            if let media = message.media, state == nil || message.publishSeq == "0" {
                ChatImage(attachment: media, hiddenInitially: false, message: message, compact: true)
                    .id(message.liveKey).layoutPriority(1)
            } else if state != nil, message.mine, let preview = runtime.imagePreview(for: message) {
                Button(action: show) {
                    Image(uiImage: preview).resizable().scaledToFill().frame(width: 76, height: 56)
                        .clipShape(.rect(cornerRadius: 9))
                }.accessibilityLabel(L10n.ui("图片")).layoutPriority(1)
            }
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .foregroundStyle(.white)
        .padding(.leading, 9).padding(.trailing, 11).padding(.vertical, 6)
        .background(Color(white: 0.075).opacity(opaque ? 1 : 0.78), in: .rect(cornerRadius: 17))
        .background {
            if scrollable {
                GeometryReader { proxy in
                    Color.clear.preference(key: CommentFrames.self, value: [proxy.frame(in: .scrollView)])
                }
            }
        }
    }
}
