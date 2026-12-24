import CoreLocation
import Foundation

struct HikingWaypoint: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    var title: String
    var note: String
    let createdAt: Date
    let photoURL: URL?
    let symbol: String
    var distanceMeters: Double?
    var altitudeMeters: Double?
}

enum HikingWaypointError: LocalizedError {
    case inactive, missingTitle, invalidLocation, invalidPhoto
    var errorDescription: String? {
        switch self {
        case .inactive: "请先开始一次徒步，再添加标记。"
        case .missingTitle: "请输入标记名称。"
        case .invalidLocation: "尚未取得可用的标记位置。"
        case .invalidPhoto: "无法读取这张照片，请重新选择。"
        }
    }
}
