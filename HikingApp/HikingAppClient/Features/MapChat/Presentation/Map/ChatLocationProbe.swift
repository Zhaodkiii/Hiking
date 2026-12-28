import Combine
import MapKit
import SwiftUI

enum ChatMapError: LocalizedError {
    case location, outside, unavailable, changed
    var errorDescription: String? {
        switch self {
        case .location: L10n.ui("定位不可用或精度不足，请检查定位权限和信号。")
        case .outside: L10n.ui("只有确认在地点范围内才能共享位置。")
        case .unavailable: L10n.ui("地点边界尚未核实，暂时无法共享。")
        case .changed: L10n.ui("共享资格已变化，请重新进入会话。")
        }
    }
}

enum ChatMapGeometry {
    static func cell(_ point: CLLocationCoordinate2D, anonymous: Bool) -> String {
        let scale = anonymous ? 100.0 : 400.0
        let x = Int(floor(point.longitude * scale)), y = Int(floor(point.latitude * scale))
        return "\(anonymous ? "g" : "a"):\(x):\(y)"
    }

    static func identity(_ fix: CLLocation, geometry: HikingGeometry) -> String {
        let point = MKMapPoint(fix.coordinate)
        var inside = false
        for polygon in geometry.polygons {
            var contained = false
            for ring in polygon where ring.count >= 4 {
                let vertices = ring.compactMap { item -> MKMapPoint? in
                    guard item.count == 2 else { return nil }
                    return MKMapPoint(.init(latitude: item[1], longitude: item[0]))
                }
                for (a, b) in zip(vertices, vertices.dropFirst()) {
                    let nearest = project(point, a, b)
                    if point.distance(to: nearest) <= fix.horizontalAccuracy { return "unknown" }
                    if (a.y > point.y) != (b.y > point.y),
                       point.x < a.x + (point.y - a.y) * (b.x - a.x) / (b.y - a.y) {
                        contained.toggle()
                    }
                }
            }
            inside = inside || contained
        }
        return inside ? "onsite" : "offsite"
    }

    private static func project(_ p: MKMapPoint, _ a: MKMapPoint, _ b: MKMapPoint) -> MKMapPoint {
        let x = b.x - a.x, y = b.y - a.y
        let t = min(1, max(0, ((p.x - a.x) * x + (p.y - a.y) * y) / max(1e-10, x*x + y*y)))
        return MKMapPoint(x: a.x + t*x, y: a.y + t*y)
    }

    static func progress(_ fix: CLLocation, lines: [[CLLocationCoordinate2D]]) -> Double? {
        let point = MKMapPoint(fix.coordinate)
        var length = 0.0, distance = Double.infinity, offset = 0.0
        for line in lines {
            for (a, b) in zip(line, line.dropFirst()) {
                let start = MKMapPoint(a), end = MKMapPoint(b)
                let foot = project(point, start, end)
                let d = point.distance(to: foot)
                if d < distance {
                    distance = d
                    offset = length + start.distance(to: foot)
                }
                length += start.distance(to: end)
            }
        }
        guard length > 0, distance <= max(50, fix.horizontalAccuracy) else { return nil }
        return min(1, offset / length)
    }
}

@MainActor
final class ChatLocationProbe: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation, Error>?
    private var timeout: Task<Void, Never>?
    private var last: (String, CLLocation)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    private var homeLookup = false

    func sample(forHome: Bool = false) async throws -> CLLocation {
        guard waiting == nil else { throw ChatMapError.location }
        homeLookup = forHome
        manager.desiredAccuracy = forHome ? kCLLocationAccuracyKilometer : kCLLocationAccuracyBest
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(forHome ? 5 : 18)) } catch { return }
                    self?.finish(.failure(ChatMapError.location))
                }
                if !forHome && manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
                else { locationManagerDidChangeAuthorization(manager) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        timeout?.cancel()
        manager.stopUpdatingLocation()
        waiting?.resume(with: result)
        waiting = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard waiting != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
        case .notDetermined: if homeLookup { finish(.failure(ChatMapError.location)) }
        default: finish(.failure(ChatMapError.location))
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let value = locations.last, value.horizontalAccuracy > 0, value.horizontalAccuracy <= (homeLookup ? 20_000 : 100),
              abs(value.timestamp.timeIntervalSinceNow) < (homeLookup ? 900 : 8) else { return }
        finish(.success(value))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code != .locationUnknown { finish(.failure(ChatMapError.location)) }
    }

    func prepare(room: ChatRoom, runtime: ChatRuntime) async throws -> ChatPresenceInput {
        last = nil
        guard let id = room.destinationId else { throw ChatMapError.unavailable }
        let destination = try await runtime.destinationAPI.destination(id, exactBoundary: true)
        guard destination.quality == "verified", let geometry = destination.geometry,
              let revision = destination.boundaryRevision, revision == room.boundaryRevision else {
            throw ChatMapError.unavailable
        }
        let fix = try await sample()
        let identity = ChatMapGeometry.identity(fix, geometry: geometry)
        if identity == "onsite" { last = (room.id, fix) }
        return ChatPresenceInput(identity: identity, boundaryRevision: revision,
                                 sampledAt: fix.timestamp.ISO8601Format(), consentVersion: 1)
    }

    func preview(room: ChatRoom, runtime: ChatRuntime) async throws -> ChatLocPreview {
        guard let (id, fix) = last, id == room.id, let revision = room.boundaryRevision else {
            throw ChatMapError.outside
        }
        last = nil
        return try await runtime.api.post("rooms/\(room.id)/location-preview/", body: ChatPreviewLocationBody(
            areaKey: ChatMapGeometry.cell(fix.coordinate, anonymous: false), sampledAt: fix.timestamp.ISO8601Format(),
            boundaryRevision: revision, accuracyBand: fix.horizontalAccuracy <= 50 ? "good" : "medium"))
    }
}
