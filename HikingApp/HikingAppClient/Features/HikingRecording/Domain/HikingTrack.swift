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
    var importedHistory = false
    var hasElevation = false
    var ascentText: String { hasElevation ? "\(Int(ascentMeters.rounded())) m" : "—" }
    var descentText: String { hasElevation ? "\(Int(descentMeters.rounded())) m" : "—" }
    var movingSeconds: Int? = nil
    var statsVersion = "1"
    var planID: UUID? = nil
}

enum HikingPauseReason: String {
    case user, permissionDenied, storageError, interrupted, imported, unknown

    var title: String {
        switch self {
        case .user: L10n.ui("徒步已暂停")
        case .permissionDenied: L10n.ui("记录所需权限未开启，已暂停")
        case .storageError: L10n.ui("本地写入失败，已暂停")
        case .interrupted: L10n.ui("上次录制中断，已恢复进度")
        case .imported: L10n.ui("已载入 GPX 轨迹")
        case .unknown: L10n.ui("已恢复未完成活动")
        }
    }
}

struct HikingTrackHeader {
    var id = UUID().uuidString
    var activity: String
    var referenceID: String?
    var publishedReference: HikingPublishedReference? = nil
    var referenceReversed = false
    var plan: HikingPlanRecordingContext? = nil
    var startedAt = Date()
    var endedAt: Date?
    var seconds = 0.0
    var distance = 0.0
    var ascent = 0.0
    var descent = 0.0
    var movingSeconds: Double? = 0
    var segment = 0
    nonisolated static let currentStatsVersion = "4"
    var statsVersion = HikingTrackHeader.currentStatsVersion
    // ended marks completion. For open activities nil means recording.
    var pauseReason: HikingPauseReason?
}

struct HikingPlanRecordingContext: Codable, Equatable {
    let planID: UUID
    let versionID: UUID?
}
