import CoreLocation
import Foundation

nonisolated struct HikingGeometry: Codable, Equatable, Sendable {
    let type: String
    private var shape: [[[[Double]]]]
    private enum CodingKeys: String, CodingKey { case type, coordinates }

    var polygons: [[[[Double]]]] { type == "Polygon" || type == "MultiPolygon" ? shape : [] }
    var lines: [[CLLocationCoordinate2D]] {
        guard type == "MultiLineString" || type == "LineString" else { return [] }
        return (shape.first ?? []).map { $0.compactMap(Self.coordinate) }
    }

    // GeoJSON may carry elevation as a third ordinate even without a separate profile.
    func trackAltitude(at distance: Double) -> Double? {
        guard type == "LineString" || type == "MultiLineString", distance >= 0 else { return nil }
        var offset = 0.0
        for line in shape.first ?? [] {
            for (a, b) in zip(line, line.dropFirst()) {
                guard let start = Self.coordinate(a), let end = Self.coordinate(b) else { return nil }
                let length = CLLocation(latitude: start.latitude, longitude: start.longitude)
                    .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
                if length > 0, distance <= offset + length {
                    guard a.count >= 3, b.count >= 3 else { return nil }
                    return a[2] + (b[2] - a[2]) * (distance - offset) / length
                }
                offset += length
            }
        }
        return nil
    }

    var startCoordinate: CLLocationCoordinate2D? {
        guard type == "LineString" || type == "MultiLineString", let first = shape.first?.first?.first else { return nil }
        return Self.coordinate(first)
    }

    var hasValidReferenceGeometry: Bool {
        guard type == "MultiLineString" || type == "LineString", let raw = shape.first else { return false }
        return raw.allSatisfy { $0.allSatisfy { Self.coordinate($0) != nil } } && HikingReferencePath.isUsable(lines)
    }

    static func preview(_ segments: [[CLLocationCoordinate2D]]) -> Self {
        let lines = segments.filter { $0.count > 1 }.map { line in
            let step = max(1, line.count / 160)
            let indices = Array(stride(from: 0, to: line.count - 1, by: step)) + [line.count - 1]
            return indices.map { [line[$0].longitude, line[$0].latitude] }
        }
        return Self(type: "MultiLineString", shape: [lines])
    }

    static func polygon(_ vertices: [CLLocationCoordinate2D]) -> Self {
        let ring = vertices.map { [$0.longitude, $0.latitude] }
        return Self(type: "Polygon", shape: [[ring + Array(ring.prefix(1))]])
    }

    static func multiPolygon(_ polygons: [[[[Double]]]]) -> Self {
        Self(type: "MultiPolygon", shape: polygons)
    }

    private init(type: String, shape: [[[[Double]]]]) {
        self.type = type
        self.shape = shape
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        switch type {
        case "MultiPolygon": shape = try container.decode([[[[Double]]]].self, forKey: .coordinates)
        case "Polygon", "MultiLineString": shape = [try container.decode([[[Double]]].self, forKey: .coordinates)]
        case "LineString": shape = [[try container.decode([[Double]].self, forKey: .coordinates)]]
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unsupported map geometry")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        switch type {
        case "MultiPolygon": try container.encode(shape, forKey: .coordinates)
        case "LineString": try container.encode(shape.first?.first ?? [], forKey: .coordinates)
        default: try container.encode(shape.first ?? [], forKey: .coordinates)
        }
    }

    static func coordinate(_ point: [Double]) -> CLLocationCoordinate2D? {
        guard point.count >= 2 else { return nil }
        let result = CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
        return CLLocationCoordinate2DIsValid(result) ? result : nil
    }
}

struct HikingRegion: Decodable, Identifiable {
    var id: String { regionCode }
    let regionCode: String
    let name: String
}

nonisolated struct HikingDestination: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let regionCode: String
    var regionName: String? = nil
    let summary: String?
    let centerLon: Double?
    let centerLat: Double?
    let aliases: [String]
    let status: String
    let revision: Int
    var geometry: HikingGeometry?
    var boundaryObject: HikingBoundaryObject? = nil
    let publishedRouteCount: Int
    let activeBoundaryId: String?
    let boundaryRevision: Int?
    let quality: String?
    let draft: HikingDestinationFields?
    let draftRevision: Int?
    let allowedActions: [String]?
    let reviewCount: Int?
    let duplicateCandidates: [HikingDestination]?
    let sourceKind: String?
    let sourceRef: String?
    let updatedAt: String?
    var coverPhotoUrl: String? = nil
    var guide: HikingDestinationGuide? = nil
    var previewRoutes: [HikingPublishedRoute]? = nil
    var forecastAvailable: Bool? = nil
    var token: String? = nil
    var roomId: String? = nil
    var roomState: String? = nil

    var center: CLLocationCoordinate2D? {
        guard let centerLon, let centerLat else { return nil }
        return HikingGeometry.coordinate([centerLon, centerLat])
    }

    var stateTitle: String {
        switch status {
        case "published": L10n.ui("已公开")
        case "hidden": L10n.ui("已隐藏")
        case "merged": L10n.ui("已合并")
        default: L10n.ui("草稿")
        }
    }
}

nonisolated struct HikingDestinationFields: Codable, Equatable, Sendable {
    var name: String = ""
    var regionCode: String = ""
    var summary: String?
    var centerLon: Double?
    var centerLat: Double?
    var aliases: [String] = []
    var geometry: HikingGeometry?
    var quality: String?
    var sourceKind: String?
    var sourceRef: String?

    init() {}

    init(_ destination: HikingDestination) {
        name = destination.name
        regionCode = destination.regionCode
        summary = destination.summary
        centerLon = destination.centerLon
        centerLat = destination.centerLat
        aliases = destination.aliases
        geometry = destination.geometry
        quality = destination.quality
        sourceKind = destination.sourceKind
        sourceRef = destination.sourceRef
    }

    var center: CLLocationCoordinate2D? {
        guard let centerLon, let centerLat else { return nil }
        return HikingGeometry.coordinate([centerLon, centerLat])
    }

    // Preserve explicit nulls so an administrator can clear optional values.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(regionCode, forKey: .regionCode)
        try container.encode(summary, forKey: .summary)
        try container.encode(centerLon, forKey: .centerLon)
        try container.encode(centerLat, forKey: .centerLat)
        try container.encode(aliases, forKey: .aliases)
        try container.encodeIfPresent(geometry, forKey: .geometry)
        try container.encodeIfPresent(quality, forKey: .quality)
        try container.encodeIfPresent(sourceKind, forKey: .sourceKind)
        try container.encodeIfPresent(sourceRef, forKey: .sourceRef)
    }

    enum CodingKeys: String, CodingKey {
        case name, regionCode, summary, centerLon, centerLat, aliases, geometry, quality, sourceKind, sourceRef
    }
}

nonisolated struct HikingPublishedRoute: Codable, Identifiable, Sendable {
    let id: String
    let versionId: String
    let versionNo: Int
    let title: String
    let description: String?
    let difficulty: String
    let distanceM: Double
    let ascentM: Double?
    let estimatedDurationS: Int?
    let coverage: String
    let destinationId: String?
    var destinationName: String?
    var startDistanceM: Double?
    let routeType: String?
    var geometry: HikingGeometry?
    var geometryObject: HikingRouteGeometryObject? = nil
    var placeMatch: HikingPlaceMatch? = nil
    let demo: Bool?
    let evidence: Evidence?
    var teamOnly: Bool? = nil
    var teamPhotos: [Data]? = nil
    var waypoints: [HikingOfflineWaypoints.Waypoint]? = nil
    var photos: [HikingOfflineWaypoints.Waypoint.Photo]? = nil

    struct Evidence: Codable {
        let startHit: Bool
        let endHit: Bool
        let insideM: Double
        let validTrackM: Double
        let coverageRatio: Double?
        let confidence: String
        let boundaryRevisionId: String?
    }
    let assignmentOrigin: String?
    var assignmentConfirmedAt: String? = nil
    var elevationProfile: [[ElevationSample]]? = nil

    struct ElevationSample: Codable {
        let distanceM: Double
        let altitudeM: Double
    }

    // Older imports carry these flags in the original server description.
    var needsFieldVerification: Bool {
        description?.contains("未实地核验") == true || description?.localizedCaseInsensitiveContains("not verified in the field") == true
    }
    var displayDescription: String? {
        guard description == "两步路导入 · 开发样本。难度按里程粗分，未实地核验。" else { return description }
        return L10n.ui("两步路导入 · 开发样本。难度按里程粗分，未实地核验。")
    }
    var isEstimatedDifficulty: Bool { description?.contains("粗分") == true }

    var difficultyTitle: String { HikingRouteDifficulty(rawValue: difficulty)?.title ?? difficulty }

    func replacingGeometry(_ geometry: HikingGeometry) -> Self {
        var full = self
        full.geometry = geometry
        full.geometryObject = nil
        return full
    }
}

nonisolated enum HikingRouteDifficulty: String, CaseIterable, Identifiable {
    case easy, moderate, hard, expert
    var id: Self { self }
    var title: String {
        switch self {
        case .easy: L10n.ui("简单")
        case .moderate: L10n.ui("中等")
        case .hard: L10n.ui("困难")
        case .expert: L10n.ui("高强度")
        }
    }
}

nonisolated struct HikingPage<Item: Decodable>: Decodable {
    let items: [Item]
    let nextCursor: String?
}

extension HikingPage: Sendable where Item: Sendable {}

nonisolated struct HikingDestinationCandidates: Sendable {
    struct Match: Identifiable, Sendable {
        var id: String { destination.id }
        let destination: HikingDestination
        let startHit: Bool
        let endHit: Bool
        let insideM: Double
        let coverageRatio: Double?
    }
    let items: [Match]
    let suggestedDestinationId: String?
}

struct HikingBoundaryPreview: Decodable {
    let previewId: String
    let draftRevision: Int
    let baseRevision: Int
    let added: [HikingPublishedRoute]
    let lost: [HikingPublishedRoute]
    let unchanged: [HikingPublishedRoute]
    let pending: [HikingPublishedRoute]
    let warnings: [String]
    let oldGeometry: HikingGeometry?
    let newGeometry: HikingGeometry?
}

struct HikingBoundaryHistory: Decodable, Identifiable {
    let id: String
    let revision: Int
    let geometry: HikingGeometry?
    let quality: String?
    let sourceKind: String?
    let publishedAt: String?
    let reason: String?
    let operatorName: String?

    enum CodingKeys: String, CodingKey {
        case id, revision, geometry, quality, sourceKind, publishedAt, reason
        case operatorName = "operator"
    }
}

struct HikingDestinationProposal: Decodable {
    let id: String
    let draftRevision: Int
    let duplicateCandidates: [HikingDestination]
}

struct HikingPublishedReference: Codable {
    let id: String
    let versionId: String
    let versionNo: Int
    let title: String
    let geometry: HikingGeometry
    var markers: [HikingReferenceMarker]? = nil
    #if DEBUG
    var elevationProfile: [[HikingPublishedRoute.ElevationSample]]? = nil
    #endif
}
