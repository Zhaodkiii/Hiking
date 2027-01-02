import MapKit

nonisolated struct HomeExplorePage: Decodable, Sendable {
    let items: [HikingPublishedRoute]
    let destinations: [HikingDestination]
    let nextCursor: String?
}

enum HomeLayer: String, CaseIterable {
    case mixed = "地点与线路", places = "仅地点", routes = "仅线路"
}

struct HomeExploreGroup: Identifiable {
    let place: HikingDestination?
    let routes: [HikingPublishedRoute]
    let id: String
    let coordinate: CLLocationCoordinate2D?

    init(place: HikingDestination?, routes: [HikingPublishedRoute], anchor: CLLocationCoordinate2D? = nil) {
        self.place = place
        self.routes = routes
        id = place.map { "place-" + $0.id } ?? routes.first?.id ?? ""
        coordinate = anchor ?? place?.center.map { HikingCoordinates.display($0) } ?? routes.lazy.compactMap(\.homeStart).first
    }

    func showsPlaceCard(in layer: HomeLayer) -> Bool {
        guard let place else { return false }
        return layer == .places || routes.count != 1 || place.publishedRouteCount > 1
    }

    var target: String { routes.count == 1 ? routes[0].id : id }
    var label: String {
        if let place {
            return place.name + " " + L10n.ui("{1} 条线路", "\(place.publishedRouteCount)")
        }
        return routes.first?.homeMapLabel ?? ""
    }

    static func make(routes: [HikingPublishedRoute], places: [HikingDestination],
                     layer: HomeLayer, area: MKMapRect?, distance: HomeDistance) -> [Self] {
        let index = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byPlace = Dictionary(grouping: routes, by: \.destinationId)
        var seen = Set<String>()
        var groups = [Self]()
        for route in routes {
            if layer != .routes, let key = route.destinationId, let place = index[key] {
                if seen.insert(key).inserted {
                    groups.append(Self(place: place, routes: byPlace[key] ?? []))
                }
            } else if layer != .places {
                groups.append(Self(place: nil, routes: [route]))
            }
        }
        if layer == .places || (layer != .routes && distance == .all) {
            for place in places where layer == .places || place.publishedRouteCount == 0 {
                guard distance == .all || place.publishedRouteCount > 0, seen.insert(place.id).inserted else { continue }
                let group = Self(place: place, routes: [])
                groups.append(group)
            }
        }
        guard let area else { return groups }
        return groups.compactMap { group in
            if let coordinate = group.coordinate, area.contains(MKMapPoint(coordinate)) { return group }
            let inside = group.routes.filter { route in
                route.homeStart.map { area.contains(MKMapPoint($0)) } ?? false
            }
            guard !inside.isEmpty else { return nil }
            return Self(place: group.place, routes: inside, anchor: inside.first?.homeStart)
        }
    }
}

/// The drawer and map use the same route order, including while a single route is highlighted.
struct HomeBrowsePreview {
    let group: HomeExploreGroup
    let route: HikingPublishedRoute?
    let parentID: String?
    var focusID: String { route?.id ?? group.id }

    init?(groups: [HomeExploreGroup], selection: String?, layer: HomeLayer) {
        guard let selection, let group = groups.first(where: {
            $0.id == selection || $0.routes.contains { $0.id == selection }
        }) else { return nil }
        self.group = group
        route = group.routes.first { $0.id == selection }
        let hasPlaceCard = group.showsPlaceCard(in: layer)
        parentID = route != nil && hasPlaceCard ? group.id : nil
    }
}

/// Integer millidegrees give nearby pans a common cache key. Never transmit a GPS fix.
struct HomeWindow: Equatable {
    let west, south, east, north: Int
    let distance, layer: String

    init(rect: MKMapRect?, distance: HomeDistance, layer: HomeLayer) {
        self.distance = switch distance {
        case .all: "all"
        case .short: "short"
        case .medium: "medium"
        case .long: "long"
        }
        self.layer = switch layer {
        case .mixed: "mixed"
        case .places: "places"
        case .routes: "routes"
        }
        guard let rect, !rect.isNull, !rect.isEmpty, rect.minY.isFinite, rect.maxY.isFinite, rect.width < MKMapRect.world.width * 0.65,
              rect.minX >= 0, rect.maxX <= MKMapRect.world.width else {
            (west,south,east,north) = (-180000,-90000,180000,90000)
            return
        }
        let a = HikingCoordinates.wgs84(MKMapPoint(x:rect.minX,y:rect.maxY).coordinate, from:.gcj02)
        let b = HikingCoordinates.wgs84(MKMapPoint(x:rect.maxX,y:rect.minY).coordinate, from:.gcj02)
        let span = max(b.longitude-a.longitude,b.latitude-a.latitude)
        let step = max(2, Int(pow(2.0, floor(log2(max(2, span * 200))))))
        func edge(_ point: Double, _ upper: Bool, _ maxValue: Int) -> Int {
            let units = point * 1000 / Double(step)
            let value = Int(upper ? ceil(units) : floor(units)) * step
            return min(maxValue,max(-maxValue,value))
        }
        west = edge(a.longitude,false,180000)
        south = edge(a.latitude,false,90000)
        east = edge(b.longitude,true,180000)
        north = edge(b.latitude,true,90000)
    }

    var query: [String:String] {
        ["west":String(west),"east":String(east),"north":String(north),"south":String(south),
         "distance":distance,"layer":layer,"markers":"direct"]
    }
    var key: String { query.sorted { $0.key < $1.key }.map(\.value).joined(separator: ":") }
}

nonisolated struct HomeWindowPage: Decodable, Sendable {
    let items: [HikingPublishedRoute]
    let destinations: [HikingDestination]
    let markers: [HikingDestination]?
    let nextCursor: String?
    // Only older servers return an overview without any actual destinations.
    nonisolated struct Cell: Decodable, Sendable {
        let lon, lat: Double
        let places: Int
    }
    let clusters: [Cell]?

    func detailQueries(in window: HomeWindow) -> [[String: String]] {
        guard markers == nil, items.isEmpty, destinations.isEmpty, window.layer != "routes",
              let clusters else { return [] }
        var remaining = clusters.filter { $0.places > 0 }.sorted { $0.places > $1.places }
        var requests: [[String: String]] = []
        // Legacy map-window returns real places only up to a 3° span.
        while let cell = remaining.first, requests.count < 6 {
            let x = Int((cell.lon * 1000).rounded()), y = Int((cell.lat * 1000).rounded())
            let west = max(window.west, x - 1499), east = min(window.east, x + 1499)
            let south = max(window.south, y - 1499), north = min(window.north, y + 1499)
            remaining.removeAll {
                abs($0.lon - cell.lon) < 1.49 && abs($0.lat - cell.lat) < 1.49
            }
            guard west < east, south < north else { continue }
            requests.append(["west": String(west), "east": String(east), "north": String(north),
                             "south": String(south), "layer": "places", "distance": window.distance])
        }
        return requests
    }
}
