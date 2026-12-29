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

    var target: String { routes.count == 1 ? routes[0].id : id }
    var label: String {
        if let place {
            return place.name + (routes.isEmpty ? "" : L10n.ui(" · {1}条", "\(routes.count)"))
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
            for place in places where (layer == .places || place.publishedRouteCount == 0) && seen.insert(place.id).inserted {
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
        let hasPlaceCard = group.place != nil && (group.routes.count > 1 || layer == .places)
        parentID = route != nil && hasPlaceCard ? group.id : nil
    }
}

struct HomeMapCluster: Identifiable {
    let coordinate: CLLocationCoordinate2D
    var groups: [HomeExploreGroup]
    var density: HomeDensity? = nil
    var id: String { groups.first?.id ?? "density-\(coordinate.latitude)-\(coordinate.longitude)" }

    static func make(_ groups: [HomeExploreGroup], scale: Double) -> [Self] {
        var clusters = [Self]()
        for group in groups {
            guard let coordinate = group.coordinate else { continue }
            let point = MKMapPoint(coordinate)
            if let i = clusters.firstIndex(where: {
                let other = MKMapPoint($0.coordinate)
                let width = group.place == nil && $0.groups[0].place == nil ? 80.0 : 145.0
                return abs(point.x - other.x) < width * scale && abs(point.y - other.y) < 44 * scale
            }) {
                clusters[i].groups.append(group)
            } else {
                clusters.append(Self(coordinate: coordinate, groups: [group]))
            }
        }
        return clusters
    }
}

/// Integer millidegrees give nearby pans a common cache key. Never transmit a GPS fix.
struct HomeWindow: Equatable {
    let west, south, east, north: Int
    let overview: Bool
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
            overview = true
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
        overview = max(east-west,north-south) > 3000
    }

    var query: [String:String] {
        ["west":String(west),"east":String(east),"north":String(north),"south":String(south),
         "distance":distance,"layer":layer,"overview":overview ? "true" : "false"]
    }
    var key: String { query.sorted { $0.key < $1.key }.map(\.value).joined(separator: ":") }
}

nonisolated struct HomeDensity: Decodable, Sendable {
    let lon, lat: Double
    let routes, places: Int
}

nonisolated struct HomeWindowPage: Decodable, Sendable {
    let items: [HikingPublishedRoute]
    let destinations: [HikingDestination]
    let clusters: [HomeDensity]?
    let nextCursor: String?
}
