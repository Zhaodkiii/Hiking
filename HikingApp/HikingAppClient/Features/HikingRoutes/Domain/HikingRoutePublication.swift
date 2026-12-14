import Foundation

struct HikingRoutePublicationInput: Codable, Equatable {
    var title = ""
    var description = ""
    var destinationId: String?
    var destinationName: String?
    var difficulty = HikingRouteDifficulty.moderate.rawValue
    var routeType = "out_and_back"
    var coverage = "partial"
    var estimatedDurationMinutes: Int?
    var trimStartM: Int?
    var trimEndM: Int?
    var waypointIDs: Set<UUID> = []
    var attachmentIDs: Set<UUID> = []
    var gpx: String?
    var gpxName: String?
    var includeGPXWaypoints: Bool?
}

struct HikingRoutePublicationPreview: Codable, Identifiable {
    var id: UUID { previewId }
    let previewId: UUID
    let expiresAt: String
    let geometry: HikingGeometry
    let distanceM: Double
    let waypoints: [Waypoint]
    let photos: [Photo]
    let title: String
    let destinationId: UUID
    let warnings: [String]?
    let destinationName: String?
    let sourceActivityId: UUID?
    let sourceRevision: Int64?

    struct Waypoint: Codable, Identifiable {
        let id: UUID
        let name: String
        let lon: Double
        let lat: Double
        let category: String?
        let description: String?
    }

    struct Photo: Codable, Identifiable {
        let id: UUID
        let waypointId: UUID?
    }
}

struct HikingRoutePublicationDraft: Codable, Equatable {
    struct Submission: Codable, Equatable {
        let previewID: UUID
        let key: UUID
    }

    struct Published: Codable, Equatable {
        let routeID: String
        let versionID: String
        let versionNo: Int
        var withdrawn = false
    }

    var input = HikingRoutePublicationInput()
    var lastPreviewID: UUID?
    var submission: Submission?
    var published: Published?
}

struct HikingOwnedRoute: Decodable, Identifiable {
    var id: String { route.id }
    let route: HikingPublishedRoute
    let status: String
    let sourceActivityId: UUID?
    let trim: [Double]?
    let operatorLocked: Bool
    var published: HikingRoutePublicationDraft.Published {
        .init(routeID:route.id,versionID:route.versionId,versionNo:route.versionNo,withdrawn:status != "published")
    }

    init(from decoder: Decoder) throws {
        route = try HikingPublishedRoute(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        status = try values.decode(String.self, forKey:.status)
        sourceActivityId = try values.decodeIfPresent(UUID.self,forKey:.sourceActivityId)
        trim = try values.decodeIfPresent([Double].self,forKey:.trim)
        operatorLocked = try values.decodeIfPresent(Bool.self,forKey:.operatorLocked) ?? false
    }

    private enum CodingKeys: String, CodingKey { case status, sourceActivityId, trim, operatorLocked }
}
