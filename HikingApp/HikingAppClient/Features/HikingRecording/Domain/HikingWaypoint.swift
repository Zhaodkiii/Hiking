import CoreLocation
import Foundation

struct HikingWaypoint: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    var title: String
    var note: String
    let createdAt: Date
    let photoURL: URL?
    var additionalPhotoURLs: [URL] = []
    var photoURLs: [URL] { [photoURL].compactMap { $0 } + additionalPhotoURLs }
    let symbol: String
    var distanceMeters: Double?
    var altitudeMeters: Double?
}

struct HikingWaypointAttachment {
    static let limit = 9
    let data: Data
    var digest: String?
    var capture: HikingPhotoCapture?
    var markup: HikingPhotoMarkup?
}

enum HikingWaypointError: LocalizedError {
    case inactive, missingTitle, invalidLocation, invalidPhoto
    var errorDescription: String? {
        switch self {
        case .inactive: L10n.ui("请先开始一次徒步，再添加标记。")
        case .missingTitle: L10n.ui("请输入标记名称。")
        case .invalidLocation: L10n.ui("尚未取得可用的标记位置。")
        case .invalidPhoto: L10n.ui("无法读取这张照片，请重新选择。")
        }
    }
}
