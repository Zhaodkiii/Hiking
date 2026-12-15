import SwiftUI

/// Public rooms always publish an approximate cell. Precise team positions
/// remain a separate, opt-in capability of private team rooms.
struct HikingLiveSharing: View {
    let sharing: ChatPublicShare
    var enabled = true
    @Environment(\.dynamicTypeSize) private var typeSize

    private var requested: Bool { sharing.request != nil }
    private var active: Bool { requested && sharing.mine != nil }

    var body: some View {
        Toggle(isOn: Binding(get: { requested }, set: { value in
            if value { sharing.start() } else { sharing.stop() }
        })) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(active ? "共享中" : "共享位置").font(.subheadline.weight(.semibold))
                    if requested && !active { ProgressView().controlSize(.mini) }
                }
                Text("含场外成员可见\n约 200–300 米")
                    .font(.caption2).foregroundStyle(.primary.opacity(0.78))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(0.82)
            }
        }
        .toggleStyle(.switch)
        .tint(.outingGreen)
        .disabled(!enabled && !requested)
        .padding(.leading, 13).padding(.trailing, 8)
        .padding(.vertical, 5)
        .frame(minHeight: 50)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .accessibilityIdentifier("live.share")
        .accessibilityLabel(active ? "共享中" : "共享位置")
        .accessibilityHint("现场成员可见，包括场外成员。仅显示约二百到三百米的片区。")
    }
}
