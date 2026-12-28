import SwiftUI

enum RecordingRouteDistance {
    static func text(_ meters: Double) -> String {
        if meters >= 1000 { return String(format: "%.1f km", meters / 1000) }
        return "\(Int(max(0, meters).rounded())) m"
    }
}

struct RecordingRouteGuidance: View {
    @ObservedObject var session: HikingRecordingSession
    let onOverview: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var alertInk: Color {
        scheme == .dark ? Color(red: 1, green: 0.79, blue: 0.53) : Color(red: 0.55, green: 0.18, blue: 0.015)
    }
    private var alertSurface: Color {
        scheme == .dark ? Color(red: 0.24, green: 0.12, blue: 0.04) : Color(red: 1, green: 0.94, blue: 0.84)
    }

    var body: some View {
        if session.mapReferenceID != nil {
            let now = Date()
            Button(action: onOverview) {
                if session.recordingRouteOffCourse(at: now), case .offRoute(let meters) = session.deviationStatus {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(L10n.ui("偏离参考线约 {1} 米", "\(meters)")).font(.subheadline.bold())
                        Text(L10n.ui("查看线路")).font(.caption.bold()).fixedSize()
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(.background, in: .capsule)
                    }
                    .foregroundStyle(alertInk)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 46)
                    .background(alertSurface, in: .rect(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(alertInk.opacity(0.24)) }
                    .shadow(color: .black.opacity(0.10), radius: 4, y: 2)
                    .accessibilityIdentifier("recording.offRoute")
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "flag.fill")
                            .font(.title3).foregroundStyle(HikingDiscoveryStyle.forest)
                            .accessibilityHidden(true)
                        let progress = session.recordingRouteProgress(at: now)
                        VStack(alignment: .leading, spacing: 4) {
                            if let marker = progress?.marker, let distance = progress?.markerDistance {
                                Text(L10n.ui("前方 ") + RecordingRouteDistance.text(distance) + " · " + marker.name)
                                    .font(.headline).lineLimit(1)
                            } else {
                                Text(session.recordingRouteName).font(.headline).lineLimit(1)
                            }
                            Text(subtitle(at: now)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .contentShape(.rect)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(session.recordingRouteOffCourse(at: now) ? L10n.ui("查看线路") : L10n.ui("管理跟线"))
            .accessibilityIdentifier("recording.guidance")
        }
    }

    private func subtitle(at now: Date) -> String {
        guard session.reliableRecordingFix(at: now) != nil else { return L10n.ui("等待准确定位") }
        switch session.deviationStatus {
        case .approaching(let meters):
            return L10n.ui("尚未到达线路 · 距线路约 ") + RecordingRouteDistance.text(Double(meters))
        case .weakSignal: return L10n.ui("定位精度不足，暂停偏航判断")
        case .waiting: return L10n.ui("等待可靠定位")
        default: break
        }
        guard let progress = session.recordingRouteProgress(at: now) else { return L10n.ui("暂无法判断所在路段") }
        let prefix = progress.segmented ? L10n.ui("本段剩余") : L10n.ui("剩余")
        return (session.referenceReversed ? L10n.ui("反向 · ") : "") + prefix + " " + RecordingRouteDistance.text(progress.remaining)
    }
}
