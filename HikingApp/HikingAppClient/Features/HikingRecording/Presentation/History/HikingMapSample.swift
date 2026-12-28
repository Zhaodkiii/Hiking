import MapKit
import SwiftUI

struct HikingMapSample: Equatable {
    let timestamp: Double?
    let altitude: Double?
    var segmentReason: String?

    func speed(to next: Self, meters: Double) -> Double? {
        guard let start = timestamp, let end = next.timestamp, (0.001...30).contains(end - start),
              meters.isFinite, meters >= 0 else { return nil }
        return meters * 3.6 / (end - start)
    }
}

extension HikingTrackStore {
    func mapSamples(for id: String) throws -> [[HikingMapSample]] {
        var result: [[HikingMapSample]] = []
        try forEachDisplayFix(id) { fix, date, segment, reason in
            if result.count == segment { result.append([]) }
            let altitude = (0...15).contains(fix.verticalAccuracy) ? fix.altitude : nil
            result[segment].append(HikingMapSample(timestamp: date?.timeIntervalSince1970,
                                                    altitude: altitude, segmentReason: reason))
        }
        return result
    }
}

enum HikingMapMode: String, CaseIterable {
    case normal = "普通"
    case speed = "速度"
    case altitude = "海拔"

    static let colors: [UIColor] = [.systemBlue, .systemTeal, .systemOrange, .systemPink]
    var thresholds: [Double] {
        switch self {
        case .normal: []
        case .speed: [3, 6, 10]
        case .altitude: [500, 1500, 3000]
        }
    }

    func band(_ value: Double?) -> Int {
        guard let value, value.isFinite else { return -1 }
        return thresholds.filter { value >= $0 }.count
    }
}

struct HikingMapLegend: View {
    @Binding var mode: HikingMapMode
    var hasSpeed = true
    var hasAltitude = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Menu {
                Picker(L10n.ui("轨迹颜色"), selection: $mode) {
                    ForEach(HikingMapMode.allCases, id: \.self) { item in
                        Text(L10n.ui(item.rawValue)).tag(item)
                    }
                }
            } label: {
                Label(L10n.ui(mode.rawValue), systemImage: "paintpalette")
                    .font(.subheadline.bold())
                    .frame(minHeight: 36)
            }
            if mode == .speed && !hasSpeed {
                Text(L10n.ui("缺少有效速度数据"))
            } else if mode == .altitude && !hasAltitude {
                Text(L10n.ui("缺少有效海拔数据"))
            } else if mode != .normal {
                Text(mode == .speed ? L10n.ui("速度 km/h") : L10n.ui("海拔 m")).bold()
                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { index in
                        let values = mode.thresholds
                        let label = index == 0 ? "<\(Int(values[0]))" : "≥\(Int(values[index - 1]))"
                        VStack(spacing: 2) {
                            Capsule().fill(Color(uiColor: HikingMapMode.colors[index])).frame(height: 5)
                            Text(label)
                        }
                    }
                }.frame(width: 174)
                Label(L10n.ui("未知"), systemImage: "minus").foregroundStyle(.secondary)
            }
        }
        .font(.caption2.monospacedDigit())
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }
}
