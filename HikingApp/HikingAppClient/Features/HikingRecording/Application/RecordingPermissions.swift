import CoreLocation

struct RecordingPermissions: Equatable {
    let location: CLAuthorizationStatus
    let motionAllowed: Bool
    let precise: Bool
    // nil means the feature is unavailable on this platform.
    let liveActivities: Bool?

    enum Step { case basic, denied, restricted, background, ready }

    var step: Step {
        switch location {
        case .notDetermined: .basic
        case .denied: .denied
        case .restricted: .restricted
        case .authorizedWhenInUse: .background
        case .authorizedAlways: motionAllowed ? .ready : .background
        @unknown default: .restricted
        }
    }

    var canStart: Bool { step == .ready }
}

/// A persistent preference alone must never start GPS. Only the exact draft
/// armed while recording is eligible for a background location wake.
@MainActor
final class RecordingRecovery {
    private let defaults: UserDefaults
    private static let armedKey = "hiking.recording.armedDraft"
    private let preference = "hiking.recording.autoResume"
    private let requested = "hiking.recording.requestedAlways"
    let supported: Bool
    let inBackground: () -> Bool

    init(defaults: UserDefaults, supported: Bool, inBackground: @escaping () -> Bool) {
        self.defaults = defaults
        self.supported = supported
        self.inBackground = inBackground
    }

    var enabled: Bool {
        get { defaults.bool(forKey: preference) }
        set { defaults.set(newValue, forKey: preference) }
    }
    var triedAlways: Bool {
        get { defaults.bool(forKey: requested) }
        set { defaults.set(newValue, forKey: requested) }
    }
    var armedID: String? {
        get { defaults.string(forKey: Self.armedKey) }
        set { defaults.set(newValue, forKey: Self.armedKey) }
    }

    static var hasArmedDraft: Bool { UserDefaults.standard.string(forKey: armedKey) != nil }

    func eligible(id: String, checkpoint: Date, now: Date) -> Bool {
        // A late wake (e.g. the following day) must not record a different outing.
        supported && enabled && armedID == id && (0...7200).contains(now.timeIntervalSince(checkpoint))
    }
}
