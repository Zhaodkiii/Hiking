import MapKit
import SwiftUI

struct HomeRegion: Identifiable {
    let name: String
    let context: String
    let rect: MKMapRect
    var id: String { context + "|" + name }

    static func matches(_ text: String, name: String, parents: [String]) -> Bool {
        func normalized(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                .filter { !$0.isWhitespace && !"·,，".contains($0) }
        }
        func short(_ s: String) -> String {
            if s.count > 2, let last = s.last, "省市区县".contains(last) { return String(s.dropLast()) }
            return s
        }
        let query = normalized(text)
        let target = normalized(name)
        guard query.count >= 2, !target.isEmpty else { return false }
        if target.hasPrefix(query) { return true }
        // Accept optional province/city qualifiers, never a parent match alone.
        var prefixes: Set<String> = [""]
        for parent in parents.map(normalized) {
            prefixes.formUnion(prefixes.flatMap { [$0 + parent, $0 + short(parent)] })
        }
        return prefixes.contains { prefix in
            guard !prefix.isEmpty, query.hasPrefix(prefix) else { return false }
            let rest = query.dropFirst(prefix.count)
            return rest.count >= 2 && target.hasPrefix(rest)
        }
    }

    static func find(_ query: String) async throws -> [HomeRegion] {
        guard query.count >= 2 else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .address
        request.addressFilter = MKAddressFilter(including: [.administrativeArea, .subAdministrativeArea, .locality, .subLocality])
        let response: MKLocalSearch.Response
        do {
            response = try await MKLocalSearch(request: request).start()
        } catch let error as MKError where error.code == .placemarkNotFound { return [] }
        try Task.checkCancellation()
        var seen = Set<String>()
        return response.mapItems.compactMap { item -> HomeRegion? in
            // The address representations lack district, administrative levels and radius.
            let p = item.placemark
            guard let name = item.name, item.pointOfInterestCategory == nil, p.thoroughfare == nil,
                  p.subThoroughfare == nil, CLLocationCoordinate2DIsValid(item.location.coordinate) else { return nil }
            var levels = [String]()
            for value in [p.administrativeArea, p.subAdministrativeArea, p.locality, p.subLocality].compactMap({ $0 })
                where !value.isEmpty && !levels.contains(value) { levels.append(value) }
            guard levels.last == name else { return nil }
            let parents = Array(levels.dropLast())
            guard matches(query, name: name, parents: parents) else { return nil }
            let subtitle = parents.isEmpty ? (p.country ?? "") : parents.joined(separator: " · ")
            let radius = (p.region as? CLCircularRegion)?.radius ?? 0
            let fallback: Double = p.subLocality != nil ? 12000 : p.locality != nil ? 35000 : 180000
            let center = MKMapPoint(item.location.coordinate)
            let meters = min(750000, max(1200, radius > 0 ? radius : fallback))
            let span = meters * MKMapPointsPerMeterAtLatitude(item.location.coordinate.latitude)
            let rect = MKMapRect(x: center.x - span, y: center.y - span, width: span * 2, height: span * 2)
            let result = Self(name: name, context: subtitle, rect: rect)
            return seen.insert(result.id).inserted ? result : nil
        }
    }
}

@MainActor @Observable
final class HomeRegionWindow {
    let region: HomeRegion
    private(set) var rect: MKMapRect
    private(set) var request = UUID()
    private(set) var places: [HikingDestination] = []
    private(set) var routes: [HikingPublishedRoute] = []
    private(set) var loading = true
    private(set) var failed = false
    private(set) var cursor: String?
    private(set) var moved = false

    init(_ region: HomeRegion) {
        self.region = region
        rect = region.rect
    }

    func refresh(in area: MKMapRect? = nil) {
        if let area {
            rect = area
            moved = true
            routes = []
            places = []
            cursor = nil
        }
        failed = false
        loading = true
        request = UUID()
    }

    func load(api: DestinationAPI) async {
        let key = request
        let window = HomeWindow(rect: rect, distance: .all, layer: .mixed)
        do {
            let page = try await api.window(window, region: "", cursor: cursor, onCache: { _ in })
            guard !Task.isCancelled, key == request else { return }
            var ids = Set(places.map(\.id))
            places += (page.destinations + (page.markers ?? [])).filter { ids.insert($0.id).inserted }
            var versions = Set(routes.map(\.versionId))
            routes += page.items.filter { versions.insert($0.versionId).inserted }
            cursor = cursor == page.nextCursor ? nil : page.nextCursor
        } catch {
            guard !Task.isCancelled, key == request else { return }
            failed = true
        }
        loading = false
    }
}
