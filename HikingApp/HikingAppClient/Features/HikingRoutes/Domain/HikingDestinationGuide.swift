import CoreLocation
import Foundation

nonisolated struct HikingDestinationGuide: Codable, Sendable {
    let highestElevationM: Int?
    let season: String?
    let transport: String?
    private let photosValue: [String]?
    private let sightsValue: [HikingDestinationPoint]?
    private let servicesValue: [HikingDestinationPoint]?
    private let monthsValue: [Int]?
    private let updatesValue: [HikingDestinationUpdate]?

    enum CodingKeys: String, CodingKey {
        case highestElevationM, season, transport
        case photosValue = "photos", sightsValue = "sights", servicesValue = "services"
        case monthsValue = "bestMonths", updatesValue = "updates"
    }

    var photos: [String] { photosValue ?? [] }
    var sights: [HikingDestinationPoint] { sightsValue ?? [] }
    var services: [HikingDestinationPoint] { servicesValue ?? [] }
    var bestMonths: [Int] { monthsValue ?? [] }
    var updates: [HikingDestinationUpdate] { updatesValue ?? [] }
}

nonisolated struct HikingDestinationPoint: Codable, Sendable, Identifiable {
    let name: String
    let description: String?
    let photoUrl: String?
    let lon: Double?
    let lat: Double?
    private let linkedRoutes: [String]?
    enum CodingKeys: String, CodingKey {
        case name, description, photoUrl, lon, lat
        case linkedRoutes = "routeIds"
    }
    var routeIds: [String] { linkedRoutes ?? [] }
    var id: String { "\(name)|\(lon ?? 181)|\(lat ?? 91)" }
    var coordinate: CLLocationCoordinate2D? {
        guard let lon, let lat else { return nil }
        return HikingGeometry.coordinate([lon, lat])
    }
}

nonisolated struct HikingDestinationUpdate: Codable, Sendable {
    let date: String
    let title: String
    let body: String?
}

struct HikingForecastDay: Decodable, Identifiable {
    let date: String
    let code: Int
    let high: Int
    let low: Int
    let sunrise: String?
    let sunset: String?
    var id: String { date }
}
