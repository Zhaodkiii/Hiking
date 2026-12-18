import CoreLocation
import Foundation

struct HikingGeometry: Codable, Equatable {
    let type: String
    private var shape: [[[[Double]]]]
    private enum CodingKeys: String, CodingKey { case type, coordinates }

    var polygons: [[[[Double]]]] { type == "Polygon" || type == "MultiPolygon" ? shape : [] }
    var lines: [[CLLocationCoordinate2D]] {
        guard type == "MultiLineString" || type == "LineString" else { return [] }
        return (shape.first ?? []).map { $0.compactMap(Self.coordinate) }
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

struct HikingDestination: Decodable, Identifiable {
    let id: String
    let name: String
    let regionCode: String
    let summary: String?
    let centerLon: Double?
    let centerLat: Double?
    let aliases: [String]
    let status: String
    let revision: Int
    let geometry: HikingGeometry?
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
    var guide: HikingDestinationGuide? = nil
    var forecastAvailable: Bool? = nil

    var center: CLLocationCoordinate2D? {
        guard let centerLon, let centerLat else { return nil }
        return HikingGeometry.coordinate([centerLon, centerLat])
    }

    var stateTitle: String {
        switch status {
        case "published": "已公开"
        case "hidden": "已隐藏"
        case "merged": "已合并"
        default: "草稿"
        }
    }
}

struct HikingDestinationFields: Codable, Equatable {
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

struct HikingPublishedRoute: Codable, Identifiable {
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
    let destinationName: String?
    let startDistanceM: Double?
    let routeType: String?
    let geometry: HikingGeometry?
    var placeMatch: HikingPlaceMatch? = nil
    let demo: Bool?
    let evidence: Evidence?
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

    var difficultyTitle: String { HikingRouteDifficulty(rawValue: difficulty)?.title ?? difficulty }

    func replacingGeometry(_ geometry: HikingGeometry) -> Self {
        Self(id: id, versionId: versionId, versionNo: versionNo, title: title, description: description,
             difficulty: difficulty, distanceM: distanceM, ascentM: ascentM, estimatedDurationS: estimatedDurationS,
             coverage: coverage, destinationId: destinationId, destinationName: destinationName,
             startDistanceM: startDistanceM, routeType: routeType, geometry: geometry, demo: demo, evidence: evidence,
             waypoints: waypoints, photos: photos, assignmentOrigin: assignmentOrigin,
             assignmentConfirmedAt: assignmentConfirmedAt, elevationProfile: elevationProfile)
    }
}

enum HikingRouteDifficulty: String, CaseIterable, Identifiable {
    case easy, moderate, hard, expert
    var id: Self { self }
    var title: String {
        switch self {
        case .easy: "简单"
        case .moderate: "中等"
        case .hard: "困难"
        case .expert: "高强度"
        }
    }
}

struct HikingPage<Item: Decodable>: Decodable {
    let items: [Item]
    let nextCursor: String?
}

struct HikingDestinationCandidates: Decodable {
    struct Match: Decodable, Identifiable {
        var id: String { destination.id }
        let destination: HikingDestination
        let startHit: Bool
        let endHit: Bool
        let insideM: Double
        let validTrackM: Double
        let coverageRatio: Double?
        let confidence: String
        let algorithmVersion: String
        let boundaryRevisionId: String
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
}
