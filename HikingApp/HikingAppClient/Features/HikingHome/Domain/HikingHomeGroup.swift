import CoreLocation

struct HikingHomeGroup: Identifiable {
    let id: String
    let place: HikingDestination?
    let routes: [HikingPublishedRoute]

    var title: String { place?.name ?? routes.first?.destinationName ?? routes.first?.title ?? "" }
    var markerTitle: String {
        if let first = routes.first, first.destinationId == nil {
            return (first.distanceM / 1000).formatted(.number.precision(.fractionLength(1))) + " km"
        }
        return "\(title) · \(routes.count) 条"
    }

    var coordinate: CLLocationCoordinate2D? {
        place?.center ?? routes.lazy.compactMap { $0.geometry?.lines.first?.first }.first
    }

    static func make(routes: [HikingPublishedRoute], places: [HikingDestination]) -> [Self] {
        let byID = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        var order: [String] = []
        var buckets: [String: [HikingPublishedRoute]] = [:]
        for route in routes {
            let key = route.destinationId.map { "place:" + $0 } ?? "route:" + route.id
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(route)
        }
        return order.compactMap { key in
            guard let items = buckets[key], let first = items.first else { return nil }
            return Self(id: key, place: first.destinationId.flatMap { byID[$0] }, routes: items)
        }
    }
}
