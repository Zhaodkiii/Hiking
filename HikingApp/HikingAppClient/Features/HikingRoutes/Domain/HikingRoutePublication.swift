import Foundation

nonisolated struct HikingRoutePublicationInput: Codable, Equatable {
    var title = ""
    var description = ""
    var destinationId: String?
    var destinationName: String?
    var destinationRevision: Int?
    var difficulty = HikingRouteDifficulty.moderate.rawValue
    var routeType = "out_and_back"
    var coverage = "partial"
    var estimatedDurationMinutes: Int?
    var trimStartM: Int? = 0
    var trimEndM: Int? = 0
    var confirmedUnlocatedPhotoIds: [String]?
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
    let destinationId: UUID?
    let warnings: [String]?
    let destinationName: String?
    let sourceActivityId: UUID?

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

    nonisolated struct Published: Codable, Equatable {
        let routeID: String
        let versionID: String
        let versionNo: Int
        var withdrawn = false
    }

    var input = HikingRoutePublicationInput()
    var lastPreviewID: UUID?
    var quickKey: UUID?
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
    let updatedAtSeconds: Double?
    var published: HikingRoutePublicationDraft.Published {
        .init(routeID:route.id,versionID:route.versionId,versionNo:route.versionNo,withdrawn:status != "published")
    }

    init(from decoder: Decoder) throws {
        route = try HikingPublishedRoute(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        status = try values.decode(String.self, forKey:.status)
        sourceActivityId = try values.decodeIfPresent(UUID.self,forKey:.sourceActivityId)
        trim = try values.decodeIfPresent([Double].self,forKey:.trim)
        updatedAtSeconds = try values.decodeIfPresent(Double.self, forKey: .updatedAtSeconds)
        operatorLocked = try values.decodeIfPresent(Bool.self,forKey:.operatorLocked) ?? false
    }

    private enum CodingKeys: String, CodingKey { case status, sourceActivityId, trim, operatorLocked, updatedAtSeconds }
}

/// A local approval, its immutable upload identity and an optional final receipt.
struct HikingPublicationIntent: Codable, Identifiable {
    enum Phase: String, Codable {
        case waitingSync, prepared, uncertain, cancelling, review, publishedBeforeCancel
    }
    var id: UUID { key }
    let account: Int64
    let activityID: UUID
    let key: UUID
    let title: String
    var phase: Phase
    var input: HikingRoutePublicationInput?
    var previous: HikingRoutePublicationDraft.Published?
    var localRevision: Int?
    var sourceRevision: Int?
    var trackHash: String?
    var scope: HikingPublicationScope?
    var approvedPhotoHashes: [UUID: String]?
    var allowUnassigned: Bool?
    var makePrivate: Bool?
    var needsDestination: Bool?
    var hasAttemptedSubmission = false
    var result: HikingRoutePublicationDraft.Published?
    var uploadedFiles = 0
    var fileCount = 0
    var issue: String?

    // An older frozen upload can still be in flight when a newer local
    // revision is confirmed. Both will consume one server revision.
    static func targetRevision(server: Int, local: Int, acknowledged: Int, frozen: Int?) -> Int {
        guard local > acknowledged else { return server }
        let older = frozen.map { $0 > acknowledged && $0 < local } ?? false
        return server + (older ? 2 : 1)
    }

    var canDiscardLocally: Bool {
        !hasAttemptedSubmission && [.waitingSync, .prepared, .review].contains(phase)
    }
    var needsWork: Bool { phase != .review && phase != .publishedBeforeCancel }
    var needsReview: Bool { phase == .review }
    var status: String {
        switch phase {
        case .publishedBeforeCancel: return L10n.ui("线路已公开，取消未生效")
        case .cancelling: return L10n.ui("取消待确认")
        case .review: return L10n.ui("请重新核对公开内容")
        case .uncertain: return L10n.ui("正在确认发布结果")
        case .prepared: return fileCount > 0 ? L10n.ui("上传公开文件 {1}/{2}", "\(uploadedFiles)", "\(fileCount)") : L10n.ui("正在本机生成公开线路")
        case .waitingSync: return L10n.ui("已保存在本机，等待同步")
        }
    }

}

struct HikingPublicationScope: Codable, Equatable {
    struct Point: Codable, Equatable {
        let id: UUID
        let name, note: String
        let lat, lon: Int
    }
    struct Photo: Codable, Equatable {
        let id: UUID
        let waypoint: UUID?
    }
    var destination: UUID?
    let points: [Point]
    let photos: [Photo]

    /// Match the server's Decimal(str(value)) ROUND_HALF_UP exactly, including
    /// negative half-microdegrees and doubles just below a binary midpoint.
    static func microdegrees(_ value: Double) -> Int {
        guard value.isFinite, abs(value) <= 180,
              var decimal = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) else {
            return 0
        }
        var rounded = Decimal()
        decimal *= 1_000_000
        NSDecimalRound(&rounded, &decimal, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    init(_ value: HikingRoutePublicationPreview) {
        destination = value.destinationId
        points = value.waypoints.map { item in
            Point(id: item.id, name: item.name, note: item.description ?? "",
                  lat: Self.microdegrees(item.lat), lon: Self.microdegrees(item.lon))
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        photos = value.photos.map { Photo(id: $0.id, waypoint: $0.waypointId) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }
}
