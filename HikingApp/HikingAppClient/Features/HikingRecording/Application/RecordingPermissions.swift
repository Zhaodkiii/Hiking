import CoreLocation

struct RecordingPermissions: Equatable {
    let location: CLAuthorizationStatus
    let precise: Bool
    // nil means the feature is unavailable on this platform.
    let liveActivities: Bool?

    var canStart: Bool {
        location == .authorizedWhenInUse || location == .authorizedAlways
    }

    func needsReview(noticeSeen: Bool) -> Bool {
        !canStart || !precise || (liveActivities == false && !noticeSeen)
    }
}
