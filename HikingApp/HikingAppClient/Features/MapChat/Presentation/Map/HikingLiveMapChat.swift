import SwiftUI

/// Compact map-only controls. Keep the composer, delivery queue and read cursor
/// shared with the full conversation instead of opening a second chat client.
struct LiveMapChatControls: View {
    @Binding var showDanmaku: Bool
    @Binding var composing: Bool
    let roomID: String
    let open: () -> Void
    var recording = false
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let unread = runtime.liveUnread(in: roomID)
        HStack(spacing: 10) {
            Button { showDanmaku.toggle() } label: {
                Text("弹").font(.title3.weight(.bold))
                    .foregroundStyle(showDanmaku ? accent : Color.secondary)
                    .frame(width: 46, height: 46)
                    .background(showDanmaku ? accent.opacity(0.15) : Color.clear, in: Circle())
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel(showDanmaku ? "隐藏弹幕" : "显示弹幕")
            .accessibilityValue(showDanmaku ? "已开启" : "已关闭")
            .accessibilityIdentifier("chat.toggleComments")
            .sensoryFeedback(.selection, trigger: showDanmaku)
            Button(action: open) {
                Image(systemName: "bubble.left")
                    .font(.title3.weight(.medium))
                    .frame(width: 46, height: 46)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().stroke(.primary.opacity(0.09), lineWidth: 0.7))
            }
            .accessibilityLabel("打开群聊")
            .accessibilityValue(unread > 0 ? "\(unread) 条未读消息" : "无未读消息")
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

struct LiveMapComments: View {
    let enabled: Bool
    let composing: Bool
    let open: () -> Void
    var inset: CGFloat = 14
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if enabled && !runtime.messages.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(runtime.messages.suffix(lineCount)) { message in
                    comment(message)
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                removal: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: runtime.messages.last?.id)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
            .accessibilityIdentifier("chat.liveComments")
        }
    }

    private var lineCount: Int {
        if vertical == .compact || typeSize.isAccessibilitySize { return 1 }
        return composing ? 2 : 3
    }

    private func comment(_ message: ChatMessage) -> some View {
        let name = message.mine ? "我" : (message.author?.name ?? "徒步者")
        let state = message.clientMessageId.flatMap { runtime.pending[$0] }
        let color = message.identity == "offsite" ? Color(red: 0.71, green: 0.85, blue: 1)
                                                  : Color(red: 0.63, green: 0.98, blue: 0.71)
        return Button(action: open) {
            HStack(spacing: 7) {
                ChatPortrait(name: name, url: message.author?.avatarUrl, size: 28, live: true)
                    .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 0.7))
                    .accessibilityHidden(true)
                let identity = message.identity == "offsite" ? " · 场外" : ""
                let sender = Text(name + identity + "：").foregroundStyle(color).fontWeight(.semibold)
                Text("\(sender)\(message.shortText)").lineLimit(1)
                if let state {
                    Image(systemName: state == "failed" ? "exclamationmark.circle.fill" : "clock")
                        .foregroundStyle(state == "failed" ? .orange : .white)
                        .accessibilityLabel(state == "failed" ? "发送失败，进入群聊重试" : "等待发送")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.white)
            .padding(.leading, 5).padding(.trailing, 14).padding(.vertical, 5)
            .background(Color(red: 0.03, green: 0.12, blue: 0.07).opacity(opaque ? 1 : 0.81), in: Capsule())
            .contentShape(Capsule().inset(by: -3))
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开完整群聊")
    }
}
