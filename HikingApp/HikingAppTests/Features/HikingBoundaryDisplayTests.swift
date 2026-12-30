import MapKit
import XCTest
@testable import HikingApp

nonisolated final class HikingBoundaryDisplayTests: XCTestCase {
    @MainActor func testLiveBoundaryStyleAcrossBaseMapsAndZoomLevels() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let center = CLLocationCoordinate2D(latitude: 31, longitude: 117)
        let points = [center, .init(latitude: 31.01, longitude: 117), .init(latitude: 31, longitude: 117.01)]
        let polygon = MKPolygon(coordinates: points, count: points.count)
        for mode in TrailMapStyle.liveChoices {
            let model = HikingLiveMapSurface(layer: LiveAvatarLayer(load: { _ in nil }), people: [], destination: nil,
                routes: [], places: [], now: Date(), selectedID: .constant(nil),
                showTracks: false, mode: mode, location: nil, recenter: 0, reduceMotion: true, home: .channel("fixture"))
            let coordinator = model.makeCoordinator()
            coordinator.update(map, model: model)
            for meters in [1500.0, 40000.0] {
                map.setRegion(.init(center: center, latitudinalMeters: meters, longitudinalMeters: meters), animated: false)
                coordinator.mapView(map, regionDidChangeAnimated: false)
                let renderer = try XCTUnwrap(coordinator.mapView(map, rendererFor: polygon) as? MKPolygonRenderer)
                XCTAssertEqual(renderer.lineWidth, 1.25)
                XCTAssertEqual(renderer.lineDashPattern, [6, 4])
                XCTAssertEqual(try XCTUnwrap(renderer.fillColor).cgColor.alpha, 0.05, accuracy: 0.001)
            }
        }
    }

    func testOverviewSimplifiesOnlyDrawingAndPreservesClosedHoles() async throws {
        let ring: [[Double]] = (0..<100).map { index in
            let angle = Double(index) * .pi / 50
            return [cos(angle) * 0.001, sin(angle) * 0.001]
        }
        let outer = ring + [ring[0]]
        let hole = [[0.0,0.0], [0.00001,0], [0.00001,0.00001], [0,0]]
        let geometry = HikingGeometry.multiPolygon([[outer, hole]])
        let overview = await HikingBoundaryDisplay.polygons(geometry, tolerance: HikingBoundaryDisplay.tolerance(metersPerPoint: 70))
        let detail = await HikingBoundaryDisplay.polygons(geometry, tolerance: HikingBoundaryDisplay.tolerance(metersPerPoint: 1))
        let polygon = try XCTUnwrap(overview.first)
        XCTAssertEqual(polygon.count, 2)
        XCTAssertLessThan(polygon[0].count, outer.count)
        XCTAssertEqual(polygon[0].first?.latitude, polygon[0].last?.latitude)
        XCTAssertEqual(polygon[0].first?.longitude, polygon[0].last?.longitude)
        XCTAssertEqual(polygon[1].count, hole.count)
        XCTAssertEqual(detail.first?.first?.count, outer.count)
        XCTAssertEqual(geometry.polygons.first?.first, outer)
    }
}
