import MapKit
import SwiftUI

/// Never animate the bounds of a live MKMapView. The request and projected
/// route points are independent of the card's animated display size.
struct HomeTrailSnapshot: View {
    let routes: [HikingPublishedRoute]
    let place: HikingDestination?
    var paletteOffset = 0
    var areaAPI: DestinationAPI? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var areaDrawing: Drawing?
    @State private var routeDrawing: Drawing?
    private var drawing: Drawing? {
        get { routes.isEmpty ? areaDrawing : routeDrawing }
        nonmutating set {
            if routes.isEmpty { areaDrawing = newValue } else { routeDrawing = newValue }
        }
    }

    private struct Key: Equatable {
        let versions: [String]
        let geometry: [HikingGeometry?]
        let placeID: String?
        let revision: Int?
        let boundary: String?
        let scheme: ColorScheme
    }

    private struct Drawing {
        let key: Key
        let background: UIImage?
        let paths: [[[CGPoint]]]
    }

    private static let size = CGSize(width: 390, height: 260)

    var body: some View {
        let key = Key(versions: routes.map(\.versionId), geometry: routes.map(\.geometry),
                      placeID: place?.id, revision: place?.revision, boundary: place?.boundaryObject?.sha256, scheme: scheme)
        Color.clear
            .overlay {
                if let drawing, drawing.key == key {
                    Canvas { context, size in
                        let scale = max(size.width / Self.size.width, size.height / Self.size.height)
                        let rect = CGRect(x: (size.width - Self.size.width * scale) / 2,
                                          y: (size.height - Self.size.height * scale) / 2,
                                          width: Self.size.width * scale, height: Self.size.height * scale)
                        if let image = drawing.background {
                            context.draw(Image(uiImage: image), in: rect)
                        }
                        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
                            .scaledBy(x: scale, y: scale)
                        if routes.isEmpty && drawing.paths.isEmpty {
                            let dot = CGRect(x: size.width / 2 - 4, y: size.height / 2 - 4, width: 8, height: 8)
                            context.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 3)
                            context.fill(Path(ellipseIn: dot), with: .color(.outingGreen))
                        }
                        for (index, lines) in drawing.paths.enumerated() {
                            let color = HikingTrailPalette.color(at: paletteOffset + index)
                            var path = Path()
                            for line in lines {
                                path.addLines(line)
                                if routes.isEmpty { path.closeSubpath() }
                            }
                            path = path.applying(transform)
                            if routes.isEmpty {
                                context.fill(path, with: .color(.outingGreen.opacity(0.28)), style: .init(eoFill: true))
                                context.stroke(path, with: .color(.white.opacity(0.95)),
                                               style: .init(lineWidth: 3.2, lineJoin: .round))
                                context.stroke(path, with: .color(.outingGreen),
                                               style: .init(lineWidth: 1.6, lineJoin: .round))
                                continue
                            }
                            let width = min(3.4, max(2, 3.4 * scale))
                            context.stroke(path, with: .color(.white),
                                           style: .init(lineWidth: width + 2, lineCap: .round, lineJoin: .round))
                            context.stroke(path, with: .color(color),
                                           style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
                            if let start = lines.first?.first?.applying(transform) {
                                let radius = min(5, max(2.5, 5 * scale))
                                let dot = Path(ellipseIn: CGRect(x: start.x - radius, y: start.y - radius,
                                                                 width: radius * 2, height: radius * 2))
                                context.stroke(dot, with: .color(.white), lineWidth: 3)
                                context.fill(dot, with: .color(color))
                            }
                            if let end = lines.last?.last?.applying(transform) {
                                let radius = min(10, max(5, 10 * scale))
                                let circle = CGRect(x: end.x - radius, y: end.y - radius,
                                                    width: radius * 2, height: radius * 2)
                                context.fill(Path(ellipseIn: circle), with: .color(.white))
                                var flag = context.resolve(Image(systemName: "flag.checkered"))
                                flag.shading = .color(.black)
                                context.draw(flag, in: circle.insetBy(dx: radius * 0.4, dy: radius * 0.4))
                            }
                        }
                    }
                } else {
                    Image(systemName: "map").foregroundStyle(.secondary)
                }
            }
            .allowsHitTesting(false)
            .task(id: key) { await load(key) }
    }

    private func load(_ key: Key) async {
        if drawing?.key == key, drawing?.background != nil, drawing?.paths.isEmpty == false { return }
        var lines = key.geometry.map { HikingCoordinates.project($0?.lines ?? []).filter { $0.count > 1 } }
        if routes.isEmpty, let place, let api = areaAPI {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            var source = place
            if place.boundaryObject == nil, place.geometry == nil,
               let local = await HikingLocalSpatial.shared.destination(server: api.baseURL, id: place.id),
               local.revision == place.revision {
                source = local
            }
            // Older map windows can lack boundary metadata even for a mapped place.
            if source.geometry == nil, source.boundaryObject == nil, !Task.isCancelled,
               let detail = try? await api.destination(place.id), detail.id == place.id {
                source = detail
            }
            guard !Task.isCancelled else { return }
            if let geometry = try? await HikingBoundaryLoader.shared.load(source, api: api) {
                lines = await HikingBoundaryDisplay.polygons(geometry, tolerance: 20)
            }
            guard !Task.isCancelled else { return }
        }
        var bounds = lines.joined().joined().reduce(MKMapRect.null) {
            $0.union(MKMapRect(origin: MKMapPoint($1), size: .init(width: 1, height: 1)))
        }
        if bounds.isNull, let center = place?.center {
            bounds = MKMapRect(origin: MKMapPoint(HikingCoordinates.display(center)), size: .init(width: 1, height: 1))
        }
        guard !bounds.isNull else { return }
        // Keep tracks inside the central square even when the cover is cropped to the inset.
        let height = max(lines.isEmpty ? 16000 : 400, max(bounds.width, bounds.height) * 1.32)
        let width = height * Self.size.width / Self.size.height
        let rect = MKMapRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        func project(_ point: (CLLocationCoordinate2D) -> CGPoint) -> [[[CGPoint]]] {
            lines.map { $0.map { $0.map(point) } }
        }
        // Keep the tracks visible offline and while the basemap loads.
        drawing = Drawing(key: key, background: nil, paths: project {
            let p = MKMapPoint($0)
            return CGPoint(x: (p.x - rect.minX) * Self.size.width / width,
                           y: (p.y - rect.minY) * Self.size.height / height)
        })
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        let options = MKMapSnapshotter.Options()
        options.size = Self.size
        options.mapRect = rect
        options.traitCollection = UITraitCollection(userInterfaceStyle: key.scheme == .dark ? .dark : .light)
        let config = MKStandardMapConfiguration(elevationStyle: .flat)
        config.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = config
        let renderer = MKMapSnapshotter(options: options)
        defer { renderer.cancel() }
        guard let snapshot = try? await renderer.start(), !Task.isCancelled else { return }
        drawing = Drawing(key: key, background: snapshot.image, paths: project { snapshot.point(for: $0) })
    }
}
