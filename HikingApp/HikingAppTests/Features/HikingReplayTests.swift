import XCTest
import SwiftUI
import SceneKit
import MapKit
@testable import HikingApp

nonisolated final class HikingReplayTests: XCTestCase {
    private func p(_ x: Double) -> CLLocationCoordinate2D { .init(latitude: 0, longitude: x) }

    @MainActor func testReplayOnlyPlacesAnchoredPhotosAndConvertsCoordinatesOnce() throws {
        let a = CLLocationCoordinate2D(latitude: 30.2, longitude: 120.1)
        let b = CLLocationCoordinate2D(latitude: 30.21, longitude: 120.1)
        let lines = [[a, b]]
        let path = try XCTUnwrap(HikingReplayPath(lines: lines, heights: []))
        let url = URL(fileURLWithPath: "/tmp/example.jpg")
        let marker = HikingWaypoint(id: UUID().uuidString, coordinate: a, title: "山脚", note: "",
                                    createdAt: Date(), photoURL: url, symbol: "flag", distanceMeters: 0)
        let photos = [HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: "沿途", localURL: url,
                                                    segmentID: "s", offsetMM: 500000),
                      HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: "未知", localURL: url)]
        let local = HikingLocalPublication(source: UUID(), path: PublicationPath(lines, segmentIDs: ["s"]),
                                           points: [marker], photos: photos, revision: 1, remoteRevision: 0)
        let stops = HikingReplayStop.make(path: path, points: [marker], source: local)
        XCTAssertEqual(stops.map(\.title), ["山脚", "沿途"])
        let anchor = try XCTUnwrap(stops.first?.coordinate)
        XCTAssertLessThan(PublicationPath.meters(anchor, path.frame(at: 0).coordinate), 0.01)
        XCTAssertEqual(try XCTUnwrap(stops.last?.distance), 500, accuracy: 0.1)
        let cut = try XCTUnwrap(HikingReplayPath(lines: lines, heights: [], start: 50))
        XCTAssertTrue(HikingReplayStop.make(path: cut, points: [marker], source: local).isEmpty)
    }

    func testNoJumpDistanceAndSeeking() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0),p(0),p(0.01)], [p(11),p(11.01)]],
                                                heights: [[0,0,60],[100,50]]))
        XCTAssertEqual(path.length, 2224, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(path.photoDistance(at: p(11.005))), path.length * 0.75, accuracy: 1)
        XCTAssertNil(path.photoDistance(at: p(5)), "A gap between track segments is not part of the route")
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

    func testHikingGradeAndChartRespectGaps() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0),p(0.001)], [p(3),p(3.001)]],
                                                heights: [[5,16],[805,794]]))
        XCTAssertEqual(try XCTUnwrap(path.grade(at: 0.25)), 9.89, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(path.grade(at: 0.75)), -9.89, accuracy: 0.05)
        XCTAssertEqual(path.profile.filter(\.startsLine).count, 2)
        XCTAssertNil(HikingReplayPath(lines: [[p(0),p(0.00001)]], heights: [[1,2]])?.grade(at: 0.5))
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

    @MainActor func testRecapPausesOnlyAtSpacedPhotosAndEndsAtFinish() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0), p(0.01)]], heights: []))
        let stops = [-0.1, 0.2, 0.21, 0.8, 0.9].map { fraction in
            HikingReplayStop(coordinate: path.frame(at: fraction).coordinate, distance: path.length * fraction,
                             photo: URL(fileURLWithPath: "/tmp/\(fraction).jpg"), symbol: "photo", title: "")
        }
        let timeline = HikingRecapTimeline(path: path, stops: stops)
        XCTAssertEqual(timeline.highlights.map(\.url), [stops[1].photo!, stops[3].photo!])
        let first = try XCTUnwrap(timeline.highlights.first)
        XCTAssertEqual(timeline.frame(first.at + 0.5).progress, 0.2, accuracy: 0.001)
        XCTAssertEqual(timeline.frame(first.at + 1).photo, first.url)
        XCTAssertEqual(timeline.frame(timeline.duration).progress, 1)
        XCTAssertEqual(timeline.frame(timeline.duration).celebration, 1, accuracy: 0.001)
        XCTAssertNil(timeline.frame(timeline.duration).photo)
    }

    @MainActor func testWardrobeWalker() throws {
        let walker = HikingReplayWalker(look: TrailLook.presets[0])
        let actor = try XCTUnwrap(walker.scene?.rootNode.childNode(withName: "mapHiker", recursively: false))
        walker.pose(phase: 0.25, heading: 0, walking: true)
        XCTAssertGreaterThan(abs(try XCTUnwrap(actor.childNode(withName: "boots", recursively: false)).eulerAngles.x), 0.1)
        walker.pose(phase: 0, heading: 0, walking: false, celebration: 1)
        XCTAssertEqual(actor.eulerAngles.y, 0, accuracy: 0.01)
        XCTAssertEqual(actor.childNode(withName: "greeting", recursively: true)?.isHidden, false)
    }

    @MainActor func testReplayScreenFollowsRoute() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let points = (0...200).map { i -> CLLocationCoordinate2D in
            let t = Double(i) / 200
            return .init(latitude: 30.224 + 0.005 * t, longitude: 120.117 + 0.002 * t + 0.00065 * sin(t * 11))
        }
        let heights = points.indices.map { i -> Double? in
            let x = Double(i)
            // A ridge near the first bend, followed by a descent and a smaller rise.
            if x <= 60 { return 114 + 35 * x / 60 + 1.4 * sin(x * .pi / 10) }
            if x <= 150 { return 149 - 29 * (x - 60) / 90 + 1.2 * sin((x - 60) * .pi / 15) }
            return 120 + 10 * (x - 150) / 50
        }
        let path = try XCTUnwrap(HikingReplayPath(lines: [points], heights: [heights]))
        var record = HikingSavedRecord(id: UUID().uuidString, activity: "徒步", startedAt: .now, endedAt: .now,
                                       seconds: 863, distanceMeters: path.length, ascentMeters: 45,
                                       descentMeters: 29, pointCount: points.count)
        record.hasElevation = true
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(UIImage(named: "HikingHomeHero")?.jpegData(compressionQuality: 0.85)).write(to: url)
        let photo = HikingReplayStop(coordinate: path.frame(at: 0.46).coordinate, distance: path.length * 0.46,
                                     photo: url, symbol: "photo", title: "")
        var finishes = 0
        let screen = HikingReplayView(path: path, record: record, title: "山林徒步 · 回放测试", stops: [photo],
                                       onFinish: { finishes += 1 })
        // This manually constructed UIWindow does not inherit SwiftUI's active Scene.
        let host = UIHostingController(rootView: screen.environment(\.scenePhase, .active))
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
        func capture(_ name: String) {
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let shot = XCTAttachment(image: image)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        for index in 0..<6 {
            try await Task.sleep(for: .seconds(1))
            if index == 0 || index == 3 { capture("Walk-\(index)") }
            if !UIAccessibility.isReduceMotionEnabled {
                let center = map.convert(map.camera.centerCoordinate, toPointTo: map)
                XCTAssertLessThan(abs(center.y - map.bounds.midY), map.bounds.height * 0.28)
                let actor = map.annotations.compactMap { map.view(for: $0) }.first { pin in
                    pin.subviews.contains { $0 is HikingReplayWalker }
                }
                XCTAssertNotNil(actor)
                if let actor {
                    let location = actor.convert(CGPoint(x: actor.bounds.midX, y: actor.bounds.midY), to: map)
                    XCTAssertTrue(map.bounds.insetBy(dx: 12, dy: 72).contains(location))
                }
            }
        }
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertGreaterThan(map.camera.pitch, 0)
            XCTAssertGreaterThan(map.centerCoordinate.latitude, before.latitude)
        }
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(finishes, UIAccessibility.isReduceMotionEnabled ? 1 : 0)
        XCTAssertEqual(map.camera.pitch, 0, accuracy: 1)
        capture("Recap")
    }
}
