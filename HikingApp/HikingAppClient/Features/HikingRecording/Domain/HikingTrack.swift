import Foundation

struct HikingSavedRecord: Identifiable {
    let id: String
    let activity: String
    let startedAt: Date
    let endedAt: Date
    let seconds: Int
    let distanceMeters: Double
    let ascentMeters: Double
    let descentMeters: Double
    let pointCount: Int
    var hasElevation = false
    var ascentText: String { hasElevation ? "\(Int(ascentMeters.rounded())) m" : "—" }
    var descentText: String { hasElevation ? "\(Int(descentMeters.rounded())) m" : "—" }
    var movingSeconds: Int? = nil
}

struct HikingTrackHeader {
    var id = UUID().uuidString
    var activity: String
    var referenceID: String?
    var publishedReference: HikingPublishedReference? = nil
    var plan: HikingPlanRecordingContext? = nil
    var startedAt = Date()
    var endedAt: Date?
    var seconds = 0.0
    var distance = 0.0
    var ascent = 0.0
    var descent = 0.0
    var movingSeconds: Double? = 0
    var segment = 0
}

struct HikingPlanRecordingContext: Codable, Equatable {
    let planID: UUID
    let versionID: UUID?
}
