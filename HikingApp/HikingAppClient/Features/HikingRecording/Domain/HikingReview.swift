import Foundation

/// Both the editor draft and the published local review use this representation.
struct HikingReview: Codable, Equatable {
    var rating = 0
    var reasons: Set<String> = []
    var notes = ""
    var difficulty: String?
    var conditions: Set<String> = []
    var access: Set<String> = []
    var parkingCost: String?
    var parkingSize: String?
    var photoIDs: [UUID] = []
    var coverID: UUID?

    var effectiveCoverID: UUID? {
        if let coverID, photoIDs.contains(coverID) { return coverID }
        return photoIDs.first
    }
}

enum HikingReviewError: LocalizedError {
    case unavailable, missingRecord, invalidRating, invalidPhotos, unreadablePhoto

    var errorDescription: String? {
        switch self {
        case .unavailable: "本地数据库不可用，请重新打开 App 后再试。"
        case .missingRecord: "这次活动已经删除或尚未保存。"
        case .invalidRating: "请选择 1 至 5 星。"
        case .invalidPhotos: "照片文件缺失，请移除后重新选择。"
        case .unreadablePhoto: "无法读取这张照片，请重新选择。"
        }
    }
}
