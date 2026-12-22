import MapKit
import SwiftUI

/// All stored and projected points are MapKit display coordinates.
struct HomeMapFrame {
    let center: CLLocationCoordinate2D
    let meters: Double

    func rect(size: CGSize, bottom: CGFloat) -> MKMapRect {
        let point = MKMapPoint(center)
        let width = meters * MKMapPointsPerMeterAtLatitude(center.latitude)
        let scale = width / max(1, size.width)
        let top = min(68, size.height / 3)
        let inset = min(bottom + 24, max(0, size.height - top - 44))
        return MKMapRect(x: point.x - width / 2,
                         y: point.y - (size.height + top - inset) * scale / 2,
                         width: width, height: size.height * scale)
    }

    static let china = HomeMapFrame(center: .init(latitude: 35, longitude: 104), meters: 6_500_000)
}

struct HomeMapHistory: Codable {
    let region: String
    let date: Date
    let x, y, width, height: Double

    init(region: String, rect: MKMapRect, date: Date = Date()) {
        self.region = region
        self.date = date
        x = rect.minX
        y = rect.minY
        width = rect.width
        height = rect.height
    }

    func restore(region: String, now: Date = Date()) -> MKMapRect? {
        let age = now.timeIntervalSince(date)
        guard self.region == region, (0..<86400).contains(age),
              width > 0, height > 0, width <= MKMapRect.world.width,
              (0...MKMapRect.world.height).contains(y + height / 2) else { return nil }
        return MKMapRect(x: x, y: y, width: width, height: height)
    }
}

struct HomeIPCity: Decodable {
    let city: String
    let latitude, longitude: Double

    var frame: HomeMapFrame? {
        let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        guard !city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              CLLocationCoordinate2DIsValid(point), abs(latitude) < 85,
              latitude != 0 || longitude != 0 else { return nil }
        return HomeMapFrame(center: HikingCoordinates.display(point), meters: 60_000)
    }

    static func lookup() async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 4
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://iptrustcheck.com/json?lang=zh")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

enum HomeMapOpening {
    case pending, overview, history(MKMapRect), nearby(HomeMapFrame)
}

@MainActor @Observable final class HomeMapLaunch {
    static let historyKey = "HikingHome.manualViewport.v1"
    static let ipKey = "HikingHome.allowIPCity"
    var opening = HomeMapOpening.pending
    var city: String?
    var usedIP = false
    @ObservationIgnored private(set) var interrupted = false

    func interrupt() {
        interrupted = true
    }

    static func permitsIP(_ status: CLAuthorizationStatus, consent: Bool) -> Bool {
        consent && status == .notDetermined
    }

    func start(region: String, name: String, consent: Bool, defaults: UserDefaults = .standard) async {
        guard !interrupted, case .pending = opening else { return }
        if let data = defaults.data(forKey: Self.historyKey),
           let history = try? JSONDecoder().decode(HomeMapHistory.self, from: data),
           let rect = history.restore(region: region) {
            opening = .history(rect)
            return
        }
        // An explicit region also filters the server results. Keep its camera in that region.
        if !region.isEmpty {
            if !name.isEmpty, let request = MKGeocodingRequest(addressString: name),
               let item = try? await request.mapItems.first {
                guard !interrupted, !Task.isCancelled else { return }
                opening = .nearby(.init(center: item.location.coordinate, meters: 60_000))
                return
            }
        } else {
            let status = CLLocationManager().authorizationStatus
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                if let fix = try? await ChatLocationProbe().sample(forHome: true) {
                    guard !interrupted, !Task.isCancelled else { return }
                    opening = .nearby(.init(center: HikingCoordinates.display(fix.coordinate), meters: 50_000))
                    let request = MKReverseGeocodingRequest(location: fix)
                    let label = try? await request?.mapItems.first?.addressRepresentations?.cityName
                    if !interrupted && !Task.isCancelled { city = label }
                    return
                }
            } else if Self.permitsIP(status, consent: consent),
                      let result = try? await HomeIPCity.lookup(), let frame = result.frame {
                guard !interrupted, !Task.isCancelled,
                      Self.permitsIP(CLLocationManager().authorizationStatus, consent: defaults.bool(forKey: Self.ipKey))
                else { return }
                usedIP = true
                city = result.city
                opening = .nearby(frame)
                return
            }
        }
        if !interrupted && !Task.isCancelled { opening = .overview }
    }
}
