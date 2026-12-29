import Foundation

#if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
@preconcurrency import ActivityKit
import OSLog
#endif

@MainActor
final class HikingLiveActivityCoordinator {
    var activitiesAllowed: Bool? {
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        enabled ? ActivityAuthorizationInfo().areActivitiesEnabled : nil
        #else
        nil
        #endif
    }

    private let enabled: Bool
    init(enabled: Bool) {
        self.enabled = enabled && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && NSClassFromString("XCTestCase") == nil
    }

    #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
    private typealias Live = Activity<HikingLiveAttributes>
    private typealias State = HikingLiveAttributes.ContentState
    private var pending: Task<Void, Never>?
    private var lastUpdate: ContinuousClock.Instant?
    private var lastDistance = 0.0
    private var lastAscent = 0.0
    private let log = OSLog(subsystem: "Hiking", category: "LiveActivity")

    // ActivityKit operations suspend. Preserve transition order even if the user pauses,
    // finishes and starts another hike while the previous update is still in flight.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = pending
        pending = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    private func state(header: HikingTrackHeader, running: Bool, elapsed: Double) -> State {
        State(running: running, timerStart: Date.now.addingTimeInterval(-elapsed), elapsedSeconds: Int(elapsed),
              distanceMeters: header.distance, ascentMeters: header.ascent)
    }
    #endif

    func restore(_ header: HikingTrackHeader?) {
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        guard enabled else { return }
        enqueue {
            var restored = false
            for activity in Live.activities {
                if let header, activity.attributes.hikeID == header.id, !restored {
                    restored = true
                    let state = self.state(header: header, running: false, elapsed: header.seconds)
                    await activity.update(ActivityContent(state: state, staleDate: nil))
                } else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        #endif
    }

    func update(_ header: HikingTrackHeader, running: Bool, elapsed: Double, transition: Bool) {
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        guard enabled else { return }
        if !transition {
            guard lastDistance != header.distance || lastAscent != header.ascent else { return }
            if let lastUpdate, lastUpdate.duration(to: .now) < .seconds(15) { return }
        }
        lastDistance = header.distance
        lastAscent = header.ascent
        lastUpdate = .now
        let content = ActivityContent(state: state(header: header, running: running, elapsed: elapsed), staleDate: nil)
        enqueue {
            if let current = Live.activities.first(where: { $0.attributes.hikeID == header.id }) {
                await current.update(content)
            } else if transition && running && self.activitiesAllowed == true {
                do {
                    _ = try Live.request(attributes: HikingLiveAttributes(hikeID: header.id), content: content, pushType: nil)
                } catch {
                    os_log("Could not start hiking Live Activity: %{public}@", log: self.log, type: .error, error.localizedDescription)
                }
            }
        }
        #endif
    }

    func finish(_ header: HikingTrackHeader) {
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        guard enabled else { return }
        let content = ActivityContent(state: state(header: header, running: false, elapsed: header.seconds), staleDate: nil)
        enqueue {
            for activity in Live.activities where activity.attributes.hikeID == header.id {
                await activity.end(content, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}
