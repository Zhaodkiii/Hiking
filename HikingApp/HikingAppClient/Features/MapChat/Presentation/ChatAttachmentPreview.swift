import SwiftUI

/// Both map and conversation render the same draft. The transfer may
/// finish writing bytes before the server confirms ownership of the object.
struct ChatAttachmentPreview: View {
    enum Stage {
        case preparing, offline
        case uploading(Double?)
        case uploaded
        case failed(String)
    }

    let image: UIImage?
    let stage: Stage
    let compact: Bool
    let retry: () -> Void
    let remove: () -> Void
    @ScaledMetric private var side: CGFloat = 86

    var body: some View {
        HStack(spacing: 16) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary).overlay { Image(systemName: "photo") }
                }
            }
            .frame(width: (compact ? 54 : min(100, side)), height: (compact ? 54 : min(100, side)))
            .clipShape(.rect(cornerRadius: 14))
            .accessibilityHidden(true)
            .overlay(alignment: .topTrailing) {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.caption.bold())
                        .frame(width: 24, height: 24)
                        .background(.thickMaterial, in: Circle())
                        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).offset(x: 12, y: -12)
                .accessibilityLabel(L10n.ui("移除图片")).accessibilityIdentifier("chat.image.remove")
            }
            VStack(alignment: .leading, spacing: 6) {
                status.font(.subheadline.weight(.semibold))
                switch stage {
                case .failed(let reason):
                    Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    Button(L10n.ui("重试"), action: retry)
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .accessibilityIdentifier("chat.image.retry")
                case .uploading(let progress):
                    if let progress, progress < 1 {
                        ProgressView(value: max(0, progress)).accessibilityHidden(true)
                    }
                    if !compact { Text(L10n.ui("请核对接收方和图片")).font(.caption).foregroundStyle(.secondary) }
                case .uploaded, .preparing, .offline:
                    if !compact { Text(L10n.ui("请核对接收方和图片")).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.image.preview")
    }

    @ViewBuilder private var status: some View {
        switch stage {
        case .offline:
            Label(L10n.ui("等待网络"), systemImage: "wifi.slash").foregroundStyle(.secondary)
        case .preparing:
            HStack { ProgressView().controlSize(.small); Text(L10n.ui("正在准备")) }
        case .uploading(let progress):
            HStack {
                if let progress, progress < 1 {
                    Label(L10n.ui("上传中"), systemImage: "icloud.and.arrow.up")
                    Text("\(Int(max(0, progress) * 100))%")
                        .monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text(L10n.ui("上传中"))
                }
            }
            .accessibilityIdentifier("chat.image.uploading")
        case .uploaded:
            Label(L10n.ui("图片已就绪"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.outingGreen).accessibilityIdentifier("chat.image.ready")
        case .failed:
            Label(L10n.ui("上传失败"), systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }
    }
}
