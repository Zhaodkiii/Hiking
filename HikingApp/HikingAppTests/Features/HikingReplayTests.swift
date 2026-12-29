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

    @MainActor func testVerticalRouteVisibleBeforeFirstTickAndDuringResize() throws {
        let points = [22.3, 22.33, 22.35, 22.39].map { CLLocationCoordinate2D(latitude: $0, longitude: 114.37) }
        let path = try XCTUnwrap(HikingReplayPath(lines: [Array(points.prefix(2)), Array(points.suffix(2))], heights: []))
        let coordinator = HikingReplayMap.Coordinator(path: path, stops: [], look: TrailLook.presets[0])
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        map.delegate = coordinator
        defer { map.delegate = nil }
        coordinator.install(on: map)
        let ink = try XCTUnwrap(map.subviews.compactMap { $0 as? ReplayRouteInk }.first)
        for height: CGFloat in [844, 640, 420, 236] {
            map.frame.size.height = height
            map.layoutIfNeeded()
            coordinator.show(0, overview: false, celebration: 0, cheerTime: 0, sound: false,
                             resting: false, poseTime: nil, photo: nil, map: map)
            XCTAssertTrue(ink.hasRoute)
            XCTAssertEqual(ink.progress, 0)
            XCTAssertEqual(ink.frame, map.bounds)
            for part in path.parts {
                for vertex in part {
                    XCTAssertTrue(map.bounds.contains(map.convert(vertex.coordinate, toPointTo: map)))
                }
            }
        }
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
        let stops = [-0.1, 0.32, 0.31, 0.69, 0.9].map { fraction in
            HikingReplayStop(coordinate: path.frame(at: fraction).coordinate, distance: path.length * fraction,
                             photo: URL(fileURLWithPath: "/tmp/\(fraction).jpg"), symbol: "photo", title: "")
        }
        let timeline = HikingRecapTimeline(path: path, stops: stops)
        XCTAssertEqual(timeline.highlights.map(\.url), [stops[1].photo!, stops[3].photo!])
        let first = try XCTUnwrap(timeline.highlights.first)
        XCTAssertEqual(timeline.frame(first.at + 0.5).progress, 0.32, accuracy: 0.001)
        XCTAssertNil(timeline.frame(first.at + 0.5).photo)
        XCTAssertNotNil(timeline.frame(first.at + 0.5).poseTime)
        XCTAssertEqual(timeline.frame(first.at + 1).photo, first.url)
        XCTAssertEqual(timeline.frame(timeline.duration).progress, 1)
        XCTAssertEqual(timeline.frame(timeline.duration).celebration, 1, accuracy: 0.001)
        XCTAssertNil(timeline.frame(timeline.duration).photo)
    }

    @MainActor func testPhotoCuePrefersMidpointAndKeepsOriginalPin() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0), p(0.01)]], heights: []))
        let stops = [0.0, 0.04, 0.48, 1.0].map { fraction in
            HikingReplayStop(coordinate: path.frame(at: fraction).coordinate, distance: fraction * path.length,
                             photo: URL(fileURLWithPath: "/tmp/\(fraction).jpg"), symbol: "photo", title: "")
        }
        let all = HikingRecapTimeline(path: path, stops: stops)
        XCTAssertEqual(all.highlights.count, 1)
        XCTAssertEqual(all.highlights.first?.url, stops[2].photo)
        for stop in [stops[0], stops[1], stops[3]] {
            let timeline = HikingRecapTimeline(path: path, stops: [stop])
            let cue = try XCTUnwrap(timeline.highlights.first)
            XCTAssertNil(timeline.frame(0).poseTime)
            XCTAssertNil(timeline.frame(timeline.walk * 0.25).poseTime)
            XCTAssertEqual(timeline.frame(cue.at + 1).progress, 0.5, accuracy: 0.001)
            XCTAssertEqual(timeline.frame(cue.at + 1).photo, stop.photo)
            XCTAssertEqual(timeline.displayStops.first?.coordinate.longitude, stop.coordinate.longitude)
        }
        XCTAssertTrue(HikingRecapTimeline(path: path, stops: []).highlights.isEmpty)
    }

    @MainActor func testWardrobeWalker() throws {
        let walker = HikingReplayWalker(look: TrailLook.presets[0])
        let actor = try XCTUnwrap(walker.scene?.rootNode.childNode(withName: "mapHiker", recursively: false))
        walker.pose(phase: 0.25, heading: 0, walking: true)
        XCTAssertGreaterThan(abs(try XCTUnwrap(actor.childNode(withName: "boots", recursively: false)).eulerAngles.x), 0.1)
        walker.pose(phase: 0, heading: 0, walking: false, poseTime: 0.92)
        let rig = try XCTUnwrap(actor.childNode(withName: "recapCamera", recursively: true))
        XCTAssertFalse(rig.isHidden)
        XCTAssertGreaterThan(try XCTUnwrap(rig.childNode(withName: "loadout", recursively: true)).position.y, 0.38)
        walker.pose(phase: 0, heading: 0, walking: false, celebration: 1)
        XCTAssertTrue(rig.isHidden)
        XCTAssertEqual(actor.eulerAngles.y, 0, accuracy: 0.01)
        XCTAssertEqual(actor.childNode(withName: "greeting", recursively: true)?.isHidden, false)
    }

    // Sample of the Sai Kung route used by the V8 film. No external files at runtime.
    static let saiKung: [(Double, Double, Double)] = [
        (22.371216, 114.373458, 109.3),
        (22.374147, 114.374301, 14.7),
        (22.376141, 114.376413, 6.3),
        (22.378174, 114.37761, 56.4),
        (22.378932, 114.379531, 113.9),
        (22.380568, 114.379616, 185.1),
        (22.382734, 114.378083, 242.6),
        (22.385343, 114.378225, 290.0),
        (22.387842, 114.377303, 307.4),
        (22.389742, 114.37571, 249.2),
        (22.390044, 114.374485, 201.0),
        (22.388685, 114.372113, 194.2),
        (22.387236, 114.370489, 195.2),
        (22.387369, 114.367872, 165.4),
        (22.389812, 114.366304, 138.3),
        (22.390995, 114.36582, 85.6),
        (22.392663, 114.36906, 11.3),
        (22.397099, 114.371019, 7.1),
        (22.399525, 114.369282, 5.0),
        (22.400285, 114.369507, 6.1),
        (22.402214, 114.371078, 34.0),
        (22.403845, 114.3724, 70.1),
        (22.405688, 114.37389, 71.4),
        (22.40782, 114.374451, 29.7),
        (22.411038, 114.374331, 5.3),
        (22.413974, 114.3724, 9.4),
        (22.416313, 114.372127, 17.3),
        (22.41903, 114.371058, 32.9),
        (22.419197, 114.368085, 85.0),
        (22.420764, 114.366349, 159.7),
        (22.420397, 114.362571, 92.4),
        (22.421407, 114.36031, 57.1),
        (22.421617, 114.3564, 19.9),
        (22.422146, 114.353536, 8.8),
        (22.421704, 114.350749, 4.3),
        (22.421797, 114.348187, 8.8),
        (22.422891, 114.346535, 26.0),
        (22.423507, 114.34391, 66.0),
        (22.424865, 114.34158, 102.8),
        (22.424944, 114.339049, 121.8),
        (22.424135, 114.335941, 136.5),
        (22.421613, 114.332448, 154.2),
    ]

    @MainActor func testReplayScreenKeepsEntireRouteVisible() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let samples = Self.saiKung
        let points = samples.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
        let heights = samples.map { Optional($0.2) }
        let path = try XCTUnwrap(HikingReplayPath(lines: [points], heights: [heights]))
        var record = HikingSavedRecord(id: UUID().uuidString, activity: "徒步", startedAt: .now, endedAt: .now,
                                       seconds: 15926, distanceMeters: path.length, ascentMeters: 628,
                                       descentMeters: 29, pointCount: points.count)
        record.hasElevation = true
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(UIImage(named: "HikingHomeHero")?.jpegData(compressionQuality: 0.85)).write(to: url)
        let photo = HikingReplayStop(coordinate: path.frame(at: 0.46).coordinate, distance: path.length * 0.46,
                                     photo: url, symbol: "photo", title: "")
        var finishes = 0
        let screen = HikingReplayView(path: path, record: record, stops: [photo],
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
        XCTAssertTrue(map.overlays.isEmpty)
        let ink = try XCTUnwrap(map.subviews.compactMap { $0 as? ReplayRouteInk }.first)
        XCTAssertTrue(ink.hasRoute)
        XCTAssertGreaterThan(ink.progress, 0)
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
            if index == 0 || index == 4 || index == 5 { capture("Walk-\(index)") }
            if !UIAccessibility.isReduceMotionEnabled {
                XCTAssertEqual(map.camera.pitch, 0, accuracy: 0.01)
                XCTAssertEqual(map.centerCoordinate.latitude, before.latitude, accuracy: 0.000001)
                XCTAssertEqual(map.centerCoordinate.longitude, before.longitude, accuracy: 0.000001)
                for sample in path.parts.joined() {
                    XCTAssertTrue(map.bounds.insetBy(dx: 16, dy: 64).contains(map.convert(sample.coordinate, toPointTo: map)))
                }
                XCTAssertNotNil(map.subviews.flatMap(\.subviews).first { $0 is HikingReplayWalker })
            }
        }
        try await Task.sleep(for: .seconds(10))
        XCTAssertEqual(finishes, 1)
        XCTAssertEqual(map.camera.pitch, 0, accuracy: 1)
        XCTAssertEqual(map.centerCoordinate.latitude, before.latitude, accuracy: 0.000001)
        XCTAssertEqual(map.centerCoordinate.longitude, before.longitude, accuracy: 0.000001)
        XCTAssertEqual(ink.progress, 1, accuracy: 0.001)
        capture("Recap")
    }
}
