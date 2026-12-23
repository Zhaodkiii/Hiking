import Foundation

@MainActor
protocol HikingActivityWriteAPI {
    func commitSnapshot(activityID: UUID, request: HikingSnapshotRequest) async throws -> HikingSnapshotReceipt
    func delete(activityID: UUID, baseRevision: Int, key: UUID) async throws -> HikingActivityRevisionReceipt
}

struct HikingActivityRevisionReceipt: Codable {
    let activity_id: UUID
    let server_revision: Int
    var deleted_at: String?
}

struct HikingActivityShellUpload: Codable {
    let started_at: String
    let activity_type: String
    var reference_activity_uuid: UUID?
    var reference_version_id: UUID?
    var plan_uuid: UUID?
}

struct HikingActivityWaypointUpload: Codable {
    let waypoint_id: UUID
    let object_revision: Int
    let category: String
    let geometry_kind: String
    let name: String
    let description: String
    let lon: Double
    let lat: Double
    let location_source: String
    let observed_at: String
    let sequence: Int
}

struct HikingSnapshotReceipt: Codable {
    let activity_id: UUID
    let snapshot_id: UUID
    let server_revision: Int
    let manifest_hash: String
    let track_file_id: UUID?
}

struct HikingSnapshotRequest: Encodable {
    let shell: HikingActivityShellUpload?
    let revision: HikingActivityRevisionUpload
    let waypoints: [HikingActivityWaypointUpload]
    let attachments: [Attachment]

    struct Attachment: Encodable {
        let attachment_id: UUID
        let object_revision: Int
        let role: String
        let waypoint_id: UUID?
        let sort_order: Int
        let captured_at: String?
        let segment_id: String?
        let offset_mm: Int?
        let file_id: UUID
    }

    init(job: ActivityFrozenUpload, trackFileID: UUID?, confirmed: [UUID: UUID] = [:]) throws {
        guard var body = job.body else { throw HikingActivitySyncError.invalidReceipt }
        shell = job.baseRevision == 0 ? job.shell : nil
        body.track_file_id = trackFileID
        revision = body
        waypoints = job.waypoints
        attachments = try job.attachments.map { item in
            guard let fileID = item.existingFileID ?? confirmed[item.id] else { throw HikingOSSFileError.unavailable }
            guard (item.segmentID == nil) == (item.offsetMM == nil),
                  item.segmentID?.isEmpty != true, (item.offsetMM ?? 0) >= 0 else {
                throw HikingActivitySyncError.invalidReceipt
            }
            return Attachment(attachment_id: item.id, object_revision: item.objectRevision, role: item.role,
                              waypoint_id: item.waypointID, sort_order: item.sortOrder, captured_at: item.capturedAt,
                              segment_id: item.segmentID, offset_mm: item.offsetMM,
                              file_id: fileID)
        }
    }
}

struct HikingActivityReviewUpload: Codable {
    let rating: Int
    let reasons: [String]
    let notes: String
    let difficulty: String?
    let conditions: [String]
    let access: [String]
    let parking_cost: String?
    let parking_size: String?
    let photo_attachment_ids: [UUID]
    let cover_attachment_id: UUID?
}

struct HikingActivityRevisionUpload: Codable {
    var destination_assignment: String? = nil
    var destination_id: UUID? = nil
    var track_endpoints: [[Double]]? = nil
    let snapshot_id: UUID
    let base_revision: Int
    let status: String
    let started_at: String
    let ended_at: String
    let active_s: Double
    let elapsed_s: Double
    let moving_s: Double?
    let distance_m: Double
    let ascent_m: Double?
    let descent_m: Double?
    let stats_algorithm_version: String
    var track_file_id: UUID?
    let events_complete: Bool
    var events: [HikingCloudActivityRevision.Event]?
    let waypoint_ids: [UUID]
    let attachment_ids: [UUID]
    let review: HikingActivityReviewUpload?
}
