import Foundation

struct HikingRoutePublicationInput: Codable, Equatable {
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
        var thumbnailUrl: URL?
        var thumbnailSize: Int?
        var thumbnailSha256: String?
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

struct HikingPublicationJob: Codable, Identifiable {
    struct Progress: Codable {
        let uploaded, total, publicPhotos, readyPublicPhotos, publicWaypoints: Int
    }
    struct Failure: Codable {
        let code: String
        var requestId: String? = nil
    }
    var id: UUID { jobId }
    let jobId: UUID
    let activityId: UUID
    let previewId: UUID
    let title: String
    let state: String
    let seq: Int64
    let progress: Progress
    let retryAfterS: Int?
    struct Receipt: Codable {
        let routeId: String
        let versionId: String
        let versionNo: Int
        let publishedAt: String
        var id: String { routeId }
    }
    let result: Receipt?
    let error: Failure?
    var processingDelayed: Bool? = nil
    var finished: Bool { state == "published" || state == "cancelled" }
}

/// The user's immutable approval is written before the first request.
/// A submission uses either a registered snapshot or a server-issued preview.
struct HikingPublicationIntent: Codable, Identifiable {
    enum Phase: String, Codable {
        case waitingSync, prepared, uncertain, accepted, cancelling, review, publishedBeforeCancel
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
    var previewID: UUID?
    var pendingRequest: HikingPendingPublicationRequest?
    var approvedPhotoHashes: [UUID: String]?
    var approvedPreviewHash: String?
    var needsDestination: Bool?
    var hasAttemptedSubmission = false
    var job: HikingPublicationJob?
    var issue: String?

    // An older frozen upload can still be in flight when a newer local
    // revision is confirmed. Both will consume one server revision.
    static func targetRevision(server: Int, local: Int, acknowledged: Int, frozen: Int?) -> Int {
        guard local > acknowledged else { return server }
        let older = frozen.map { $0 > acknowledged && $0 < local } ?? false
        return server + (older ? 2 : 1)
    }

    var canDiscardLocally: Bool {
        !hasAttemptedSubmission && job == nil && [.waitingSync, .prepared, .review].contains(phase)
    }
    var needsPolling: Bool { phase != .review && phase != .publishedBeforeCancel }
    var needsReview: Bool { phase == .review || job?.state == "needs_review" }
    var status: String {
        switch phase {
        case .publishedBeforeCancel: return "线路已公开，取消未生效"
        case .cancelling: return "取消待确认"
        case .review: return "请重新核对公开内容"
        case .uncertain: return "正在确认发布结果"
        case .prepared: return "等待提交"
        case .waitingSync: return "已保存在本机，等待同步"
        case .accepted:
            if job?.processingDelayed == true { return "服务器处理延迟" }
            switch job?.state {
            case "waiting_media": return "正在准备照片"
            case "building": return "正在发布线路"
            case "retry_wait": return "正在自动重试"
            case "blocked": return "发布需要处理"
            case "needs_review": return "请重新核对公开内容"
            case "waiting_source":
                guard let p = job?.progress, p.uploaded < p.total else { return "正在确认线路" }
                return "已受理，等待上传完成"
            default: return "正在确认发布结果"
            }
        }
    }

    func matchesApproval(_ preview: HikingRoutePublicationPreview) -> Bool {
        guard let scope, let sourceRevision, activityID == preview.sourceActivityId,
              preview.sourceRevision == Int64(sourceRevision), scope == HikingPublicationScope(preview)
        else { return false }
        return approvedPreviewHash == nil || approvedPreviewHash == preview.scopeHash
    }

    mutating func merge(_ next: HikingPublicationJob) -> Bool {
        // The service aliases equivalent confirmations (including different
        // previews from two devices) to the same job. The initial response is
        // authenticated by our idempotency key. After binding, pin the job ID.
        guard activityID == next.activityId else { return false }
        if let job {
            guard job.jobId == next.jobId, job.previewId == next.previewId,
                  next.seq >= job.seq, !job.finished else { return false }
            // Delay is derived at read time. Never replace the receipt at equal sequence.
            if next.seq == job.seq {
                guard next.state == job.state, let delayed = next.processingDelayed,
                      delayed != job.processingDelayed else { return false }
                self.job?.processingDelayed = delayed
                return true
            }
        } else {
            guard phase == .uncertain || phase == .cancelling || previewID == next.previewId else { return false }
            previewID = next.previewId
        }
        job = next
        if phase != .cancelling { phase = .accepted }
        else if next.state == "published", next.result != nil { phase = .publishedBeforeCancel }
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
