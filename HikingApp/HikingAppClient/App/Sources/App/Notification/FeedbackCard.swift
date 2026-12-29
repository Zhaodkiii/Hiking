import SwiftUI

struct FeedbackCard: View {
    let message: NotificationMessage?
    let store: NotificationStore
    let voiceOver: Bool
    var expanded = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @GestureState private var pressing = false

    private var actionable: Bool { message.map { store.hasAction(id: $0.id) } ?? false }
    var interactive: Bool { message != nil && (expanded || voiceOver || actionable || message?.presentation == .banner) }
    private var compact: Bool { message?.presentation == .toast && !interactive }
    var announcement: String {
        guard let message else { return L10n.ui("正在核验通知") }
        return [message.title, message.message].compactMap { $0 }.joined(separator: "，")
    }

    var body: some View {
        HStack(spacing: 4) {
            if expanded {
                ScrollView { content }.scrollIndicators(.visible)
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
            if interactive {
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.ui("关闭"))
                .accessibilityIdentifier("feedback.close")
            }
        }
        // Limit only floating feedback, leaving the underlying form and native dialogs untouched.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .buttonStyle(.plain)
        .padding(.leading, compact ? 16 : 14).padding(.trailing, interactive ? 4 : 16)
        .padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: compact ? 22 : 18, style: .continuous)
            // A material in another UIWindow cannot reliably sample the content behind it.
            shape.fill(Color(uiColor: .secondarySystemBackground).opacity(opaque ? 1 : 0.98))
            shape.strokeBorder(.quaternary, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.10), radius: 7, y: 3)
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .updating($pressing) { _, state, _ in state = true }
            .onEnded { movement in
                if !expanded && movement.translation.height < -30 && movement.startLocation.y < 44 { dismiss() }
            })
        .onChange(of: pressing) { _, value in pause(expanded || value) }
        .onChange(of: expanded, initial: true) { _, value in pause(value || pressing) }
        .onDisappear { pause(false) }
        .accessibilityAction(.escape) { dismiss() }
    }

    @ViewBuilder private var content: some View {
        if let message {
            if actionable {
                Button { store.activate(id: message.id) } label: { label(message) }
                    .accessibilityIdentifier("feedback.open")
            } else {
                label(message)
            }
        } else {
            ProgressView(L10n.ui("正在核验通知")).padding(.vertical, 6)
        }
    }

    private func label(_ message: NotificationMessage) -> some View {
        let icon: (String, Color) = switch message.level {
        case .success: ("checkmark.circle.fill", .green)
        case .info: (actionable ? "bell.badge.fill" : "info.circle.fill", .blue)
        case .warning: ("exclamationmark.triangle.fill", .orange)
        case .error: ("xmark.octagon.fill", .red)
        }
        return HStack(alignment: expanded ? .top : .center, spacing: 10) {
            Image(systemName: icon.0)
                .foregroundStyle(icon.1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let title = message.title, !title.isEmpty { Text(title).font(.headline) }
                Text(message.message).font(actionable ? .headline : .subheadline)
            }.multilineTextAlignment(.leading)
            if actionable {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: expanded ? .infinity : nil, minHeight: compact ? 32 : 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func pause(_ value: Bool) {
        if let message { store.setInteractionPaused(value, id: message.id) }
    }
    private func dismiss() {
        guard let message else { return }
        if message.presentation == .toast { store.dismissToast(id: message.id) }
        else { store.dismissBanner(id: message.id) }
    }
}
