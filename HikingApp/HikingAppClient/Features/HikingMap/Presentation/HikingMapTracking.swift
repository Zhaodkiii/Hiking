import MapKit
import Combine

extension MKUserTrackingMode {
    var hikingButton: (symbol: String, title: String, next: MKUserTrackingMode) {
        switch self {
        case .follow: ("location.fill", L10n.ui("北向跟随"), .followWithHeading)
        case .followWithHeading: ("location.north.line.fill", L10n.ui("航向跟随"), .none)
        default: ("location", L10n.ui("自由浏览"), .follow)
        }
    }

    func hikingBearing(compass: CLLocationDirection?, fix: CLLocation) -> CLLocationDirection? {
        guard self != .none else { return nil }
        if let compass, (0..<360).contains(compass) { return compass }
        guard (0..<360).contains(fix.course), fix.speed >= 0.5, (0...50).contains(fix.horizontalAccuracy),
              abs(fix.timestamp.timeIntervalSinceNow) <= 30 else { return nil }
        return fix.course
    }
}

// Only MapKit changes the displayed mode. SwiftUI updates never reapply a stale request.
@MainActor final class HikingMapTracking: ObservableObject {
    @Published private(set) var mode: MKUserTrackingMode = .none
    private weak var map: MKMapView?
    private var authorized = false
    private var wasPaused = false
    private var wasPreview = false
    private var awaitingFix = false
    private var followAnimated = true
    private var enteringHeading = false

    static func allowed(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedAlways || status == .authorizedWhenInUse
    }

    static func symbol(for mode: MKUserTrackingMode, authorization: CLAuthorizationStatus) -> String {
        allowed(authorization) ? mode.hikingButton.symbol : "location.slash"
    }

    static func markerCoordinate(raw: CLLocationCoordinate2D, native: CLLocationCoordinate2D,
                                 offline: Bool) -> CLLocationCoordinate2D {
        let projected = HikingCoordinates.mapPoint(raw)
        let point = MKMapPoint(native)
        let rawDistance = point.distance(to: MKMapPoint(raw))
        let projectedDistance = point.distance(to: MKMapPoint(projected))
        // Do not confuse ordinary offsets between two GPS samples with a datum change.
        guard min(rawDistance, projectedDistance) < 80 else { return native }
        if offline && projectedDistance + 30 < rawDistance { return raw }
        if !offline && rawDistance + 30 < projectedDistance { return projected }
        return native
    }

    func configure(_ view: MKMapView, authorization: CLAuthorizationStatus, animated: Bool,
                   paused: Bool = false, preview: Bool = false) {
        let allowed = Self.allowed(authorization) && !preview
        let resumed = wasPaused && !paused
        let leavingPreview = wasPreview && !preview
        wasPaused = paused
        wasPreview = preview
        guard view !== map || allowed != authorized || resumed else { return }
        enteringHeading = false
        let initial: MKUserTrackingMode = authorized && !resumed
            ? (map?.userTrackingMode ?? mode) : .follow
        map = view
        authorized = allowed
        awaitingFix = allowed && leavingPreview
        followAnimated = animated
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, map === view, authorized == allowed, view.delegate != nil else { return }
            view.showsUserLocation = allowed
            if awaitingFix {
                locationReady(on: view)
            } else {
                select(allowed ? initial : .none, animated: animated)
            }
            synchronize(view)
        }
    }

    // Recovery initially shows the saved track. Starting follow before MapKit has a
    // fresh fix can first zoom out to a coarse region and immediately zoom back in.
    func locationReady(on view: MKMapView) {
        guard map === view, awaitingFix, let fix = view.userLocation.location,
              fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSinceNow) < 30 else { return }
        select(.follow, animated: followAnimated)
    }

    func selectFromControl(_ request: MKUserTrackingMode, heading: CLLocationDirection?, animated: Bool) {
        guard request == .followWithHeading, authorized, let map,
              map.userTrackingMode != request, !enteringHeading,
              let fix = map.userLocation.location, fix.horizontalAccuracy >= 0,
              map.bounds.width > 0, map.bounds.height > 0,
              let camera = map.camera.copy() as? MKMapCamera else {
            select(request, animated: animated)
            return
        }

        // Measure across the screen, independent of the map's rotation.
        let bounds = map.bounds
        let left = map.convert(CGPoint(x: bounds.minX, y: bounds.midY), toCoordinateFrom: map)
        let right = map.convert(CGPoint(x: bounds.maxX, y: bounds.midY), toCoordinateFrom: map)
        let width = MKMapPoint(left).distance(to: MKMapPoint(right))
        guard width.isFinite, width > 0, !(150...250).contains(width),
              camera.centerCoordinateDistance > 0 else {
            select(request, animated: animated)
            return
        }

        awaitingFix = false
        camera.centerCoordinate = map.userLocation.coordinate
        camera.centerCoordinateDistance *= 200 / width
        if let heading, (0..<360).contains(heading) { camera.heading = heading }
        // Let the camera settle before handing rotation back to MapKit.
        enteringHeading = animated
        map.setCamera(camera, animated: animated)
        if !animated { select(request, animated: false) }
    }

    func finishHeadingTransition(on view: MKMapView) {
        guard enteringHeading, map === view else { return }
        select(.followWithHeading, animated: true)
    }

    func cancelHeadingTransition() {
        enteringHeading = false
    }

    func select(_ request: MKUserTrackingMode, animated: Bool) {
        enteringHeading = false
        awaitingFix = false
        guard let map, authorized || request == .none, map.userTrackingMode != request else { return }
        map.setUserTrackingMode(request, animated: animated)
    }

    func synchronize(_ view: MKMapView) {
        guard map === view else { return }
        let current: MKUserTrackingMode = authorized ? view.userTrackingMode : .none
        if current != mode { mode = current }
    }
}
