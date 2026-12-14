import Foundation

@MainActor
protocol HikingActivityWriteAPI {
    func putShell(activityID: UUID, request: HikingActivityShellUpload, key: UUID) async throws -> HikingActivityRevisionReceipt
    func putWaypoint(activityID: UUID, waypointID: UUID, request: HikingActivityWaypointUpload, key: UUID) async throws
    func putAttachment(activityID: UUID, attachmentID: UUID, request: HikingActivityAttachmentUpload, key: UUID) async throws
    func commit(activityID: UUID, request: HikingActivityRevisionUpload, key: UUID) async throws -> HikingActivityRevisionReceipt
    func delete(activityID: UUID, baseRevision: Int, key: UUID) async throws -> HikingActivityRevisionReceipt
}

struct HikingActivityRevisionReceipt: Codable {
    let activity_id: UUID
    let server_revision: Int
    var snapshot_id: UUID?
    var manifest_hash: String?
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
    let snapshot_id: UUID
    var object_revision: Int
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

struct HikingActivityAttachmentUpload: Codable {
    let snapshot_id: UUID
    let object_revision: Int
    let file_id: UUID
    let role: String
    let waypoint_id: UUID?
    let sort_order: Int
    var captured_at: String?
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
