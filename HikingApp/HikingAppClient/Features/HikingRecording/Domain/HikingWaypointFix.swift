import CoreLocation
import Foundation

nonisolated enum HikingWaypointFix {
    private static let maximumAccuracy: CLLocationAccuracy = 100

    enum Unavailable: LocalizedError {
        case missing, stale, lowAccuracy

        var errorDescription: String? {
            switch self {
            case .missing: L10n.ui("还没有当前位置。请确认已允许 Hiking 使用精确位置，再等地图定位。")
            case .stale: L10n.ui("当前位置尚未更新。请等定位刷新后重试。")
            case .lowAccuracy: L10n.ui("当前定位误差较大。请等误差降到 {1} 米以内后重试。", "\(Int(HikingWaypointFix.maximumAccuracy))")
            }
        }
    }

    static func validated(_ location: CLLocation?, at now: Date = .now) throws -> CLLocation {
        guard let location, CLLocationCoordinate2DIsValid(location.coordinate) else {
            throw Unavailable.missing
        }
        guard (-1...5).contains(now.timeIntervalSince(location.timestamp)) else {
            throw Unavailable.stale
        }
        guard (0...maximumAccuracy).contains(location.horizontalAccuracy) else {
            throw Unavailable.lowAccuracy
        }
        return location
    }
}
