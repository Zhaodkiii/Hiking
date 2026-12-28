import MapKit

/// Only the display copy is simplified. Identity, proximity and mileage always use WGS84 source rings.
nonisolated enum HikingBoundaryDisplay {
    typealias Polygon = [[CLLocationCoordinate2D]]

    static func frame(_ place: HikingDestination) -> MKMapRect? {
        guard let values = place.boundaryObject?.bounds, values.count == 4,
              let a = HikingGeometry.coordinate(values), let b = HikingGeometry.coordinate(Array(values.suffix(2))),
              a.longitude <= b.longitude, a.latitude <= b.latitude else { return nil }
        let first = MKMapPoint(HikingCoordinates.display(a))
        let last = MKMapPoint(HikingCoordinates.display(b))
        return MKMapRect(x: min(first.x, last.x), y: min(first.y, last.y),
                         width: max(1, abs(first.x - last.x)), height: max(1, abs(first.y - last.y)))
    }

    static func tolerance(metersPerPoint: Double) -> Double {
        if metersPerPoint < 5 { return 0 }
        if metersPerPoint < 25 { return 4 }
        if metersPerPoint < 100 { return 20 }
        return 80
    }

    @concurrent static func polygons(_ source: HikingGeometry, tolerance: Double) async -> [Polygon] {
        var result = [Polygon]()
        for polygon in source.polygons {
            var rings = Polygon()
            for ring in polygon {
                if Task.isCancelled { return [] }
                let points = ring.compactMap(HikingGeometry.coordinate)
                guard points.count >= 4 else { continue }
                let simplified = simplify(points, tolerance: tolerance)
                rings.append(simplified.map(HikingCoordinates.mapPoint))
            }
            if !rings.isEmpty { result.append(rings) }
        }
        return result
    }

    // Radial thinning is linear, even on long contour rings. Never collapse a small hole.
    private static func simplify(_ ring: [CLLocationCoordinate2D], tolerance: Double) -> [CLLocationCoordinate2D] {
        guard tolerance > 0, ring.count > 4, let first = ring.first else { return ring }
        let lat = 111_195.0, lon = lat * cos(first.latitude * .pi / 180)
        var last = first
        var output = [first]
        for point in ring.dropFirst().dropLast() {
            let dx = (point.longitude-last.longitude)*lon
            let dy = (point.latitude-last.latitude)*lat
            if dx*dx + dy*dy >= tolerance*tolerance {
                output.append(point)
                last = point
            }
        }
        guard output.count >= 3 else { return ring }
        output.append(first)
        return output
    }
}

/// Owned by one MapKit surface. Pan/zoom only changes tasks for the affected overlays.
@MainActor final class HikingBoundaryOverlay {
    private struct Key: Equatable {
        let server: URL
        let token: String
        let tolerance: Double
        let online: Bool
    }
    private var tasks = [String: Task<Void, Never>]()
    private var keys = [String: Key]()
    private var overlays = [String: [MKPolygon]]()
    private var retryAfter = [String: Date]()

    private var renderedScale: Double?

    // MapKit may reuse scaled tiles even when the simplified rings stay the same.
    func refreshStyle(_ map: MKMapView, baseMapChanged: Bool = false) {
        guard map.bounds.width > 0 else { return }
        let scale = map.visibleMapRect.width / map.bounds.width
        if !baseMapChanged, let renderedScale, abs(scale - renderedScale) < renderedScale * 0.01 { return }
        renderedScale = scale
        for shapes in overlays.values {
            for shape in shapes where shape.boundingMapRect.intersects(map.visibleMapRect) {
                map.renderer(for: shape)?.setNeedsDisplay()
            }
        }
    }

    func clear(_ map: MKMapView) {
        renderedScale = nil
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        retryAfter.removeAll()
        keys.removeAll()
        map.removeOverlays(overlays.values.flatMap { $0 })
        overlays.removeAll()
    }

    func update(_ map: MKMapView, places: [HikingDestination], api: DestinationAPI) {
        guard map.bounds.width > 0 else { return }
        let rect = map.visibleMapRect
        let scale = rect.width / map.bounds.width * MKMetersPerMapPointAtLatitude(map.centerCoordinate.latitude)
        let tolerance = HikingBoundaryDisplay.tolerance(metersPerPoint: scale)
        let online = api.cloudAllowed()
        var keep = Set<String>()
        for place in places {
            guard place.geometry != nil || place.boundaryObject != nil else { continue }
            if let frame = HikingBoundaryDisplay.frame(place) {
                guard frame.intersects(rect) else { continue }
                if places.count > 1 && max(frame.width, frame.height) * map.bounds.width / rect.width < 12 {
                    continue
                }
            } else if places.count > 1, let center = place.center,
                      !rect.contains(MKMapPoint(HikingCoordinates.display(center))) { continue }
            let id = place.id
            guard keep.insert(id).inserted else { continue }
            let key = Key(server: api.baseURL, token: place.token ?? place.boundaryObject?.sha256 ?? String(place.revision),
                          tolerance: tolerance, online: online)
            if keys[id] == key && (retryAfter[id] ?? .distantFuture) > .now { continue }
            retryAfter[id] = nil
            if keys[id]?.token != key.token || keys[id]?.server != key.server {
                map.removeOverlays(overlays.removeValue(forKey: id) ?? [])
            }
            keys[id] = key
            tasks[id]?.cancel()
            tasks[id] = Task { [weak self, weak map] in
                do {
                    // Avoid starting transfers during a short-lived zoom or a fast swipe.
                    if place.geometry == nil { try await Task.sleep(for: .milliseconds(120)) }
                    let source = try await HikingBoundaryLoader.shared.load(place, api: api)
                    try Task.checkCancellation()
                    let projected = await HikingBoundaryDisplay.polygons(source, tolerance: tolerance)
                    guard !Task.isCancelled, let self, let map, self.keys[id] == key else { return }
                    let shapes = projected.compactMap { rings -> MKPolygon? in
                        guard let outer = rings.first else { return nil }
                        let holes = rings.dropFirst().map { MKPolygon(coordinates: $0, count: $0.count) }
                        return MKPolygon(coordinates: outer, count: outer.count, interiorPolygons: holes)
                    }
                    map.removeOverlays(self.overlays[id] ?? [])
                    self.overlays[id] = shapes
                    for shape in shapes { map.insertOverlay(shape, at: 0, level: .aboveRoads) }
                    self.tasks[id] = nil
                } catch {
                    guard !Task.isCancelled, let self, self.keys[id] == key else { return }
                    self.tasks[id] = nil
                    self.retryAfter[id] = .now.addingTimeInterval(45)
                }
            }
        }
        for id in Set(keys.keys).subtracting(keep) {
            tasks.removeValue(forKey: id)?.cancel()
            map.removeOverlays(overlays.removeValue(forKey: id) ?? [])
            keys[id] = nil
            retryAfter[id] = nil
        }
    }
}
