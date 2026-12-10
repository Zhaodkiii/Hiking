#if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import Foundation

nonisolated struct HikingLiveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        let running: Bool
        let timerStart: Date
        let elapsedSeconds: Int
        let distanceMeters: Double
        let ascentMeters: Double
    }

    let hikeID: String
}
#endif
