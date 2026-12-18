import MapKit

enum HomeRouteOrder: String, CaseIterable {
    case recommended = "默认排序", shortest = "距离从短到长", longest = "距离从长到短"
}

extension HikingPublishedRoute {
    var homeStart: CLLocationCoordinate2D? {
        guard let start = geometry?.lines.lazy.compactMap({ $0.first }).first else { return nil }
        return HikingCoordinates.display(start)
    }

    var homeMapLabel: String {
        (distanceM / 1000).formatted(.number.precision(.fractionLength(1))) + " km"
    }
}

struct HomeRouteResults {
    let routes: [HikingPublishedRoute]
    let area: MKMapRect?

    func filtered(_ distance: HomeDistance, order: HomeRouteOrder = .recommended) -> [HikingPublishedRoute] {
        let matches = routes.filter { route in
            guard distance.includes(route.distanceM) else { return false }
            guard let area else { return true }
            guard let start = route.homeStart else { return false }
            return area.contains(MKMapPoint(start))
        }
        switch order {
        case .recommended: return matches
        case .shortest: return matches.sorted { $0.distanceM < $1.distanceM }
        case .longest: return matches.sorted { $0.distanceM > $1.distanceM }
        }
    }
}
