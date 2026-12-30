import CoreLocation
import SwiftUI

struct RecordingPeopleQuery: Equatable {
    let lat: Double
    let lon: Double

    static func validFix(_ fix: CLLocation?, now: Date = .now) -> CLLocation? {
        guard let fix, CLLocationCoordinate2DIsValid(fix.coordinate),
              (0...100).contains(fix.horizontalAccuracy),
              (-2...30).contains(now.timeIntervalSince(fix.timestamp)) else { return nil }
        return fix
    }

    init?(fix: CLLocation?) {
        guard let point = Self.validFix(fix)?.coordinate else { return nil }
        lat = (point.latitude * 100).rounded() / 100
        lon = (point.longitude * 100).rounded() / 100
    }

    var parameters: [String: String] {
        ["lat": String(lat), "lon": String(lon), "rounded": "true"]
    }

    static func contains(_ point: CLLocationCoordinate2D, from fix: CLLocation) -> Bool {
        CLLocationCoordinate2DIsValid(point) &&
            fix.distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude)) <= 5_000
    }
}

/// Only a fresh recording fix can start an area search. Panning has no effect.
struct RecordingPeopleHost: ViewModifier {
    let live: RecordingLiveSession
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scene
    @Environment(\.recordingMapPresented) private var covered

    private struct Request: Equatable {
        let account: Int64?
        let query: RecordingPeopleQuery?
    }

    func body(content: Content) -> some View {
        let account = runtime.destinationAPI.accountID
        let enabled = !covered && !live.explicitlyOff && scene == .active && !runtime.offline && account != nil
        let tracking = enabled && recording.phase == .recording &&
            !recording.usingTestTrack && HikingMapTracking.allowed(recording.mapAuthorization)
        let people = tracking ? RecordingPeopleQuery(fix: live.discoveryFix) : nil
        content
            .onChange(of: recording.location) { _, fix in
                if tracking { live.updateDiscoveryFix(fix) }
            }
            .task(id: tracking) {
                guard tracking else { live.updateDiscoveryFix(nil); return }
                while !Task.isCancelled {
                    live.updateDiscoveryFix(recording.location)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .task(id: Request(account: account, query: people)) {
                live.clearNearbyPeople()
                guard let people else { return }
                while !Task.isCancelled {
                    await live.loadNearbyPeople(people, runtime: runtime)
                    try? await Task.sleep(for: .seconds(12))
                }
            }
    }
}
