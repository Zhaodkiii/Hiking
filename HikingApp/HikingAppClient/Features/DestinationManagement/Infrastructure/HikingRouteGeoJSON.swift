import CoreLocation
import Foundation

struct HikingRouteGeoJSON {
    let coordinates: [[[Double]]]
    let geometry: HikingGeometry

    static func read(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 2_000_000
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ImportError.size }
        let document = try JSONDecoder().decode(Document.self, from: data)
        let segments = try document.lines.map { line in
            try line.map { point in
                guard let coordinate = HikingGeometry.coordinate(point) else { throw ImportError.coordinate }
                return [coordinate.longitude, coordinate.latitude]
            }
        }
        guard !segments.isEmpty, segments.allSatisfy({ $0.count >= 2 }),
              segments.contains(where: { Set($0).count > 1 }) else { throw ImportError.noLine }
        guard segments.reduce(0, { $0 + $1.count }) <= 12_000 else { throw ImportError.pointCount }
        let map = try JSONDecoder().decode(HikingGeometry.self, from: JSONEncoder().encode(Track(coordinates: segments)))
        return Self(coordinates: segments, geometry: map)
    }

    private struct Track: Encodable {
        let type = "MultiLineString"
        let coordinates: [[[Double]]]
    }

    private struct Document: Decodable {
        let lines: [[[Double]]]
        enum CodingKeys: String, CodingKey { case type, features, geometry, coordinates }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            switch try values.decode(String.self, forKey: .type) {
            case "FeatureCollection": lines = try values.decode([Document].self, forKey: .features).flatMap(\.lines)
            case "Feature": lines = try values.decodeIfPresent(Document.self, forKey: .geometry)?.lines ?? []
            case "LineString": lines = [try values.decode([[Double]].self, forKey: .coordinates)]
            case "MultiLineString": lines = try values.decode([[[Double]]].self, forKey: .coordinates)
            default: lines = []
            }
        }
    }

    enum ImportError: LocalizedError {
        case size, noLine, pointCount, coordinate
        var errorDescription: String? {
            switch self {
            case .size: L10n.ui("线路文件需小于 2 MB。")
            case .noLine: L10n.ui("文件里没有有效的分段轨迹。请选择含 LineString 或 MultiLineString 的 GeoJSON。")
            case .coordinate: L10n.ui("GeoJSON 含无效坐标，请检查经纬度。")
            case .pointCount: L10n.ui("线路超过 12,000 个坐标，请先简化各段轨迹。")
            }
        }
    }
}
