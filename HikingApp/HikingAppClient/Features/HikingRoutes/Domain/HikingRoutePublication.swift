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
    var scopeHash: String? = nil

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

struct HikingPublicationJob: Codable, Identifiable {
    struct Progress: Codable {
        let uploaded, total, publicPhotos, readyPublicPhotos, publicWaypoints: Int
    }
    struct Failure: Codable { let code: String }
    var id: UUID { jobId }
    let jobId: UUID
    let activityId: UUID
    let previewId: UUID
    let title: String
    let state: String
    let seq: Int64
    let progress: Progress
    let retryAfterS: Int?
    let result: HikingPublishedRoute?
    let error: Failure?
    var finished: Bool { state == "published" || state == "cancelled" }
}

/// The user's immutable approval is written before the first request.
/// Local confirmations can wait for the activity revision; only server-issued preview IDs may be posted.
struct HikingPublicationIntent: Codable, Identifiable {
    enum Phase: String, Codable {
        case waitingSync, prepared, uncertain, accepted, cancelling, review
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
    var scope: HikingPublicationScope?
    var previewID: UUID?
    var job: HikingPublicationJob?
    var issue: String?

    var needsReview: Bool { phase == .review || job?.state == "needs_review" }
    var status: String {
        switch phase {
        case .cancelling: return "取消待确认"
        case .review: return "请重新核对公开内容"
        case .uncertain: return "正在确认发布结果"
        case .prepared: return "等待提交"
        case .waitingSync: return "等待同步完成"
        case .accepted:
            switch job?.state {
            case "waiting_media": return "正在准备照片"
            case "building": return "正在发布线路"
            case "retry_wait": return "正在自动重试"
            case "blocked": return "发布需要处理"
            case "needs_review": return "请重新核对公开内容"
            case "waiting_source": return "正在同步徒步记录"
            default: return "正在确认发布结果"
            }
        }
    }

    mutating func merge(_ next: HikingPublicationJob) -> Bool {
        guard activityID == next.activityId, previewID == next.previewId else { return false }
        if let job {
            guard job.jobId == next.jobId, next.seq >= job.seq else { return false }
        }
        job = next
        if phase != .cancelling { phase = .accepted }
        issue = nil
        return true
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
    let destination: UUID
    let points: [Point]
    let photos: [Photo]

    init(_ value: HikingRoutePublicationPreview) {
        destination = value.destinationId
        points = value.waypoints.map { item in
            Point(id: item.id, name: item.name, note: item.description ?? "",
                  lat: Int((item.lat * 1_000_000).rounded()), lon: Int((item.lon * 1_000_000).rounded()))
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        photos = value.photos.map { Photo(id: $0.id, waypoint: $0.waypointId) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }
}
