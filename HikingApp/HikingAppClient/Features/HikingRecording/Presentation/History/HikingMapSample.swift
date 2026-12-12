import MapKit
import SQLite3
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
        var previous: Int32?
        try query("""
            SELECT f.segment, CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END,
                   CASE WHEN f.vacc BETWEEN 0 AND 15 THEN f.altitude END, s.start_reason
            FROM fix AS f LEFT JOIN fix_measurement AS m ON f.hike=m.hike AND f.stamp=m.stamp
            LEFT JOIN hike_segment s ON f.hike=s.hike AND f.segment=s.segment
            WHERE f.hike=? ORDER BY f.stamp
            """, [.text(id)]) { row in
            let segment = sqlite3_column_int(row, 0)
            if previous != segment { result.append([]); previous = segment }
            let timestamp = sqlite3_column_type(row, 1) == SQLITE_NULL ? nil : sqlite3_column_double(row, 1)
            let altitude = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : sqlite3_column_double(row, 2)
            let reason = result[result.count - 1].isEmpty && sqlite3_column_type(row, 3) != SQLITE_NULL
                ? Self.text(row, 3) : nil
            result[result.count - 1].append(HikingMapSample(timestamp: timestamp, altitude: altitude, segmentReason: reason))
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
                Picker("轨迹颜色", selection: $mode) {
                    ForEach(HikingMapMode.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
            } label: {
                Label(mode.rawValue, systemImage: "paintpalette")
                    .font(.subheadline.bold())
                    .frame(minHeight: 36)
            }
            if mode == .speed && !hasSpeed {
                Text("缺少有效速度数据")
            } else if mode == .altitude && !hasAltitude {
                Text("缺少有效海拔数据")
            } else if mode != .normal {
                Text(mode == .speed ? "速度 km/h" : "海拔 m").bold()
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
                Label("未知", systemImage: "minus").foregroundStyle(.secondary)
            }
        }
        .font(.caption2.monospacedDigit())
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }
}
