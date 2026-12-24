import XCTest
import SwiftUI
import SceneKit
import MapKit
@testable import HikingApp

nonisolated final class HikingReplayTests: XCTestCase {
    private func p(_ x: Double) -> CLLocationCoordinate2D { .init(latitude: 0, longitude: x) }

    func testNoJumpDistanceAndSeeking() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0),p(0),p(0.01)], [p(11),p(11.01)]],
                                                heights: [[0,0,60],[100,50]]))
        XCTAssertEqual(path.length, 2224, accuracy: 2)
        XCTAssertEqual(path.frame(at: 0.49).part, 0)
        XCTAssertEqual(path.frame(at: 0.51).part, 1)
        XCTAssertEqual(path.frame(at: 0.75).coordinate.longitude, 11.005, accuracy: 0.00001)
        XCTAssertEqual(path.frame(at: 0.25).stroke, 0.5, accuracy: 0.001)
        XCTAssertEqual(path.frame(at: 0.25).altitude ?? 0, 30, accuracy: 0.01)
        XCTAssertEqual(path.peak?.altitude, 100)
        XCTAssertEqual(path.frame(at: 2).stroke, 1, accuracy: 0.0001)
        XCTAssertEqual(path.frame(at: -1).stroke, 0)
    }

    func testPrivacyPeakAndBoundaries() throws {
        let lines = [[p(0),p(0.01),p(0.02)], [p(1),p(1.01),p(1.02)]]
        let path = try XCTUnwrap(HikingReplayPath(lines: lines, heights: [[999,77,60],[20,35,888]], start: 561, end: 700))
        let cropped = PublicationPath(lines).cropped(start: 561, end: 700)
        XCTAssertEqual(path.peak?.altitude, 77)
        XCTAssertNil(path.frame(at: 0).altitude)
        XCTAssertEqual(path.frame(at: 0).coordinate.longitude, cropped[0][0].longitude, accuracy: 0.000001)
        XCTAssertEqual(path.frame(at: 1).coordinate.longitude, cropped[1].last!.longitude, accuracy: 0.000001)
        XCTAssertNil(HikingReplayPath(lines: lines, heights: [], start: 99999))
    }

    func testInsufficientAndMissingData() throws {
        XCTAssertNil(HikingReplayPath(lines: [[p(0)],[p(1),p(1)]], heights: []))
        XCTAssertNil(HikingReplayPath(lines: [[p(179.99),p(-179.99)]], heights: []))
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0),p(0.001)]], heights: []))
        XCTAssertNil(path.peak)
        XCTAssertNil(path.frame(at: 0.5).altitude)
    }

    @MainActor func testAvatarLoadsAndMoves() throws {
        let walker = HikingReplayWalker()
        XCTAssertTrue(walker.ready)
        let root = try XCTUnwrap(walker.scene?.rootNode)
        let foot = try XCTUnwrap(root.childNode(withName: "foot_R", recursively: true))
        let base = foot.simdWorldPosition
        walker.frame.size = CGSize(width: 260, height: 260)
        for (phase, angle) in [(0.25, 32.0), (0.75, 32.0), (0.0, 180.0)] {
            walker.pose(phase: phase, heading: angle, walking: true)
            XCTAssertGreaterThan(simd_distance(base, foot.simdWorldPosition), 0.02)
            let picture = XCTAttachment(image: walker.snapshot())
            picture.name = "Ellie-\(phase)"
            picture.lifetime = .keepAlways
            add(picture)
        }
    }

    @MainActor func testReplayScreenFollowsRoute() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let points = (0...200).map { i -> CLLocationCoordinate2D in
            let t = Double(i) / 200
            return .init(latitude: 30.224 + 0.016 * t, longitude: 120.117 + 0.01 * t + 0.002 * sin(t * 12))
        }
        let heights = points.indices.map { Double(100 + min($0, 170)) as Double? }
        let path = try XCTUnwrap(HikingReplayPath(lines: [points], heights: [heights]))
        var record = HikingSavedRecord(id: UUID().uuidString, activity: "徒步", startedAt: .now, endedAt: .now,
                                       seconds: 2310, distanceMeters: path.length, ascentMeters: 170,
                                       descentMeters: 0, pointCount: points.count)
        record.hasElevation = true
        let screen = HikingReplayView(path: path, record: record, title: "山林徒步 · 回放测试")
        let host = UIHostingController(rootView: screen)
        window.rootViewController = host
        window.makeKeyAndVisible()
        func find(_ view: UIView) -> MKMapView? {
            if let map = view as? MKMapView { return map }
            for child in view.subviews { if let map = find(child) { return map } }
            return nil
        }
        try await Task.sleep(for: .seconds(1))
        let map = try XCTUnwrap(find(host.view))
        XCTAssertEqual(map.overlays.compactMap { $0 as? MKPolyline }.count, 2)
        let before = map.centerCoordinate
        try await Task.sleep(for: .seconds(3))
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertGreaterThan(map.camera.pitch, 0)
            XCTAssertGreaterThan(map.centerCoordinate.latitude, before.latitude)
        }
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = "Replay screen"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
