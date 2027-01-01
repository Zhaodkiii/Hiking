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

    @MainActor func testPhotoCuesStayAtTheirOriginalPins() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0), p(0.01)]], heights: []))
        let stops = [0.0, 0.04, 0.48, 1.0].map { fraction in
            HikingReplayStop(coordinate: path.frame(at: fraction).coordinate, distance: fraction * path.length,
                             photo: URL(fileURLWithPath: "/tmp/\(fraction).jpg"), symbol: "photo", title: "")
        }
        let all = HikingRecapTimeline(path: path, stops: stops)
        XCTAssertEqual(all.highlights.count, 2)
        XCTAssertEqual(all.highlights.first?.url, stops[2].photo)
        for stop in [stops[0], stops[1], stops[3]] {
            let timeline = HikingRecapTimeline(path: path, stops: [stop])
            let cue = try XCTUnwrap(timeline.highlights.first)
            XCTAssertEqual(timeline.frame(cue.at + 1).progress, stop.distance / path.length, accuracy: 0.001)
            XCTAssertEqual(timeline.frame(cue.at + 1).photo, stop.photo)
            XCTAssertEqual(timeline.displayStops.first?.coordinate.longitude, stop.coordinate.longitude)
        }
        XCTAssertTrue(HikingRecapTimeline(path: path, stops: []).highlights.isEmpty)
    }

    @MainActor func testMilestonesAndMixedRecap() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0), p(0.002), p(0.01)]], heights: [[1, 345, 4]]))
        let plain = HikingRecapTimeline(path: path, stops: [])
        XCTAssertEqual(plain.moments.map(\.symbol), ["mountain.2.fill", "flag.checkered"])
        XCTAssertTrue(plain.moments[0].title.contains("345"))
        let flat = try XCTUnwrap(HikingReplayPath(lines: [[p(0),p(0.01)]], heights: []))
        XCTAssertEqual(HikingRecapTimeline(path: flat, stops: []).moments.map(\.symbol), ["flag.checkered"])
        let photos = [URL(fileURLWithPath: "/a.jpg"), URL(fileURLWithPath: "/b.jpg")]
        let place = HikingReplayStop(coordinate: path.frame(at: 0.6).coordinate, distance: path.length * 0.6,
                                     photo: photos[0], group: photos, symbol: "photo", title: "")
        let flags = [0.1, 0.35, 0.85].map { fraction in
            HikingReplayStop(coordinate: path.frame(at: fraction).coordinate, distance: path.length * fraction,
                             photo: nil, symbol: "flag", title: "Trail")
        }
        let mixed = HikingRecapTimeline(path: path, stops: flags + [place])
        XCTAssertEqual(mixed.highlights.map(\.url), photos)
        XCTAssertEqual(mixed.moments.filter { $0.title == "Trail" }.count, 2)
        XCTAssertLessThanOrEqual(mixed.moments.count, 6)
        for timeline in [plain, mixed] {
            var offset = 0.0
            for event in timeline.moments {
                let at = offset + event.at
                let frame = timeline.frame(at + (event.photo == nil ? 0 : 1))
                XCTAssertEqual(frame.resting, event.photo != nil)
                if event.photo == nil {
                    XCTAssertGreaterThan(timeline.frame(at + 0.1).progress, timeline.frame(at - 0.1).progress)
                    XCTAssertNil(frame.poseTime)
                }
                XCTAssertEqual(frame.photo, event.photo)
                if event.photo == nil { XCTAssertEqual(frame.shot.badge?.title, event.title) }
                offset += event.duration
            }
            var last = 0.0
            for tick in 0...Int(timeline.duration * 60) {
                let progress = timeline.frame(Double(tick) / 60).progress
                XCTAssertGreaterThanOrEqual(progress, last - 1e-10)
                last = progress
            }
            XCTAssertEqual(last, 1)
        }
    }

    @MainActor func testSpeedClimbAndInteractionBudget() throws {
        let points = (0...100).map { p(Double($0) * 0.00009) }
        let heights = (0...100).map { Optional(Double($0) * 1.2) }
        let path = try XCTUnwrap(HikingReplayPath(lines: [points], heights: [heights]))
        var time = 0.0
        var samples = [HikingMapSample]()
        for i in 0...100 {
            if i == 42 { time += 120 }
            time += (21...30).contains(i) ? 5 : ((70...81).contains(i) ? 18 : 9)
            samples.append(HikingMapSample(timestamp: time, altitude: heights[i]))
        }
        let replay = HikingRecapTimeline(path: path, stops: [], samples: [samples])
        let symbols = replay.moments.map(\.symbol)
        XCTAssertTrue(symbols.contains("hare.fill"))
        XCTAssertTrue(symbols.contains("tortoise.fill"))
        for event in replay.moments {
            let shot = replay.frame(event.at).shot
            if event.symbol == "hare.fill" { XCTAssertGreaterThan(shot.pace, 0.8) }
            if event.symbol == "tortoise.fill" { XCTAssertLessThan(shot.pace, -0.8) }
        }
        XCTAssertTrue(HikingRecapTimeline(path: path, stops: []).moments.contains { $0.symbol == "figure.hiking" })
        let stops = (1...90).map { index in
            HikingReplayStop(coordinate: points[index], distance: path.length * Double(index) / 100,
                             photo: index.isMultiple(of: 2) ? URL(fileURLWithPath: "/p-\(index).jpg") : nil,
                             symbol: "flag", title: "Marker")
        }
        let busy = HikingRecapTimeline(path: path, stops: stops, samples: [samples])
        XCTAssertEqual(busy.highlights.count, 2)
        XCTAssertEqual(busy.moments.filter { $0.title == "Marker" }.count, 2)
        XCTAssertLessThanOrEqual(busy.moments.count, 6)
        for (a,b) in zip(busy.moments, busy.moments.dropFirst()) { XCTAssertGreaterThanOrEqual(b.at - a.at, 0.89) }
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

    @MainActor func testReplayFollowsWalkerThenRestoresOverview() async throws {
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
        var followWidth = Double.infinity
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
                let walker = try XCTUnwrap(map.subviews.flatMap(\.subviews).first { $0 is HikingReplayWalker })
                let feet = try XCTUnwrap(walker.superview).center
                XCTAssertTrue(map.bounds.insetBy(dx: map.bounds.width * 0.23, dy: 80).contains(feet))
                followWidth = min(followWidth, map.visibleMapRect.width)
            }
        }
        try await Task.sleep(for: .seconds(10))
        XCTAssertEqual(finishes, 1)
        XCTAssertEqual(map.camera.pitch, 0, accuracy: 1)
        XCTAssertTrue(map.visibleMapRect.contains(ink.extent))
        XCTAssertGreaterThan(map.visibleMapRect.width, followWidth * 2)
        XCTAssertEqual(ink.progress, 1, accuracy: 0.001)
        capture("Recap")
    }

    @MainActor func testDenseSwitchbacksSmoothOnlyTheCamera() throws {
        // 40 sharp reversals with 100 GPS samples per leg, outside any coordinate conversion region.
        var points = [CLLocationCoordinate2D]()
        for i in 0...4000 {
            let offset = Double(abs(i % 200 - 100)) / 100
            points.append(.init(latitude: 46 + Double(i) * 0.000006, longitude: 8 + offset * 0.0016))
        }
        let path = try XCTUnwrap(HikingReplayPath(lines: [points], heights: []))
        let camera = ReplayCameraTrack(path: path)
        let width = MKMapPoint(points[0]).y - MKMapPoint(points[4000]).y
        var motion = 0.0, raw = 0.0
        var previous: (x: Double, foot: Double)?
        let timeline = HikingRecapTimeline(path: path, stops: [])
        for i in 60...540 {
            let seconds = path.replayWalkDuration * Double(i) / 600
            let state = timeline.frame(seconds)
            let frame = path.frame(at: state.progress)
            let feet = MKMapPoint(frame.coordinate)
            let center = camera.center(at: state.shot.seconds, part: frame.part, feet: feet, width: width / 3)
            if let previous {
                motion += abs(center.x - previous.x)
                raw += abs(feet.x - previous.foot)
            }
            previous = (center.x, feet.x)
        }
        XCTAssertGreaterThan(raw, 0)
        XCTAssertLessThan(motion, raw * 0.1)
        print("Switchback lateral travel camera/feet", motion / raw)
        XCTAssertEqual(path.parts.count, 1)
        XCTAssertEqual(path.parts[0].count, points.count)
        for (original, vertex) in zip(points, path.parts[0]) {
            XCTAssertEqual(vertex.coordinate.latitude, original.latitude, accuracy: 1e-10)
            XCTAssertEqual(vertex.coordinate.longitude, original.longitude, accuracy: 1e-10)
            let foot = path.frame(at: vertex.distance / path.length).coordinate
            XCTAssertEqual(foot.latitude, original.latitude, accuracy: 1e-9)
            XCTAssertEqual(foot.longitude, original.longitude, accuracy: 1e-9)
        }
    }

    @MainActor func testWalkerNeverBridgesRecordingGaps() throws {
        let path = try XCTUnwrap(HikingReplayPath(lines: [[p(0),p(0.01)], [p(3),p(3.01)]], heights: []))
        for progress in [0, 0.499, 0.501, 1.0] {
            let frame = path.frame(at: progress)
            let motion = ReplayWalkerMotion(path: path, frame: frame, progress: progress,
                                            pointsPerMeter: 1, closeUp: 0, fallback: 90)
            XCTAssertEqual(motion.heading, 90, accuracy: 0.001)
            XCTAssertLessThan(hypot(motion.offset.dx, motion.offset.dy), 0.2)
        }
    }

    @MainActor private func verifyWalker(_ path: HikingReplayPath, stops: [HikingReplayStop]) {
        let timeline = HikingRecapTimeline(path: path, stops: stops)
        let camera = ReplayCameraTrack(path: path)
        let extent = ReplayRouteInk(path: path).extent
        let width = max(extent.width * 1.42, extent.height * 0.77) / 2.35
        let unit = 402 / width
        var before = [CGPoint](), after = [CGPoint]()
        for i in 0...Int(timeline.duration * 60) {
            let state = timeline.frame(Double(i) / 60)
            let frame = path.frame(at: state.progress)
            let feet = MKMapPoint(frame.coordinate)
            let center = camera.center(at: state.shot.seconds, part: frame.part, feet: feet, width: width)
            let position = CGPoint(x: (feet.x - center.x) * unit, y: (feet.y - center.y) * unit)
            let scale = unit * MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude)
            let result = ReplayWalkerMotion(path: path, frame: frame, progress: state.progress,
                                            pointsPerMeter: scale, closeUp: state.shot.closeUp, fallback: 0)
            XCTAssertLessThanOrEqual(hypot(result.offset.dx, result.offset.dy), 10.00001)
            if state.resting || state.progress == 1 || state.progress == 0 {
                XCTAssertEqual(hypot(result.offset.dx, result.offset.dy), 0, accuracy: 0.001)
            }
            if state.shot.follow == 1 && state.shot.finish == 0 {
                before.append(position)
                after.append(CGPoint(x: position.x + result.offset.dx, y: position.y + result.offset.dy))
            }
        }
        func acceleration(_ points: [CGPoint]) -> Double {
            var sum = 0.0
            for i in 2..<points.count {
                let a = points[i-2], b = points[i-1], c = points[i]
                sum += hypot(c.x - 2*b.x + a.x, c.y - 2*b.y + a.y)
            }
            return sum
        }
        let ratio = acceleration(after) / max(0.0001, acceleration(before))
        print("WALKER screen acceleration ratio", ratio)
        XCTAssertLessThan(ratio, 0.8)
    }

    #if targetEnvironment(simulator) && DEBUG
    // Use the local route library in simulator runs. No GPX files are bundled in the app.
    @MainActor func testRouteLibraryTracking() async throws {
        let library = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "data/routes")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: library.path), "Requires local route fixtures")
        for name in ["安徽—浙江/徽杭古道/徽杭古道－江南村至浙川村", "江西/武功山/武功山－石鼓寺往返金顶",
                     "西藏/冈仁波齐/冈仁波齐－转山外圈", "香港/麦理浩径/麦理浩径－第02段"] {
            try await checkRoute(library.appending(path: name + ".gpx"))
        }
        // A repeatable speed fixture with a brisk stretch and an easy stretch.
        let file = URL.temporaryDirectory.appending(path: "Pace-\(UUID().uuidString).gpx")
        defer { try? FileManager.default.removeItem(at: file) }
        let samples = (0...100).map { i in
            let lat = 22.406 + Double(i) * 0.00009
            let lon = 114.371 + 0.00025 * sin(Double(i) * 0.1)
            return #"<trkpt lat="\#(lat)" lon="\#(lon)"><ele>12</ele></trkpt>"#
        }.joined()
        let gpx = "<gpx version=\"1.1\" creator=\"test\"><trk><trkseg>" + samples + "</trkseg></trk></gpx>"
        try gpx.write(to: file, atomically: true, encoding: .utf8)
        try await checkRoute(file)
    }

    @MainActor private func checkRoute(_ file: URL) async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try await HikingHistoryImportReplayTests.importTrack(file, in: root)
        let record = try XCTUnwrap(session.records.first)
        var samples = try session.store?.mapSamples(for: record.id) ?? []
        if file.lastPathComponent.hasPrefix("Pace-") {
            var time = 0.0
            samples = [(0...100).map { i in
                time += (21...30).contains(i) ? 5 : ((70...81).contains(i) ? 18 : 9)
                return HikingMapSample(timestamp: time, altitude: 12)
            }]
        }
        let path = try XCTUnwrap(HikingReplayPath(lines: session.segments(for: record), heights: samples.map { $0.map(\.altitude) }))
        let photoURL = root.appending(path: "sample.jpg")
        try XCTUnwrap(UIImage(named: "HikingHomeHero")?.jpegData(compressionQuality: 0.85)).write(to: photoURL)
        let secondURL = root.appending(path: "dawn.jpg")
        try XCTUnwrap(UIImage(named: "LoginDawn")?.jpegData(compressionQuality: 0.85)).write(to: secondURL)
        func stop(_ fraction: Double, _ title: String, _ photo: URL? = nil) -> HikingReplayStop {
            HikingReplayStop(coordinate: path.frame(at: fraction).coordinate, distance: path.length * fraction,
                             photo: photo, symbol: photo == nil ? "flag.fill" : "photo", title: title)
        }
        let flags = [stop(0.19, "山间小径"), stop(0.61, "观景台")]
        let photos = [stop(0.36, "", photoURL), stop(0.81, "", secondURL)]
        let stops: [HikingReplayStop]
        switch file.lastPathComponent.prefix(2) {
        case "麦理": stops = flags + photos
        case "徽杭": stops = photos
        case "冈仁": stops = flags
        default: stops = []
        }
        if file.lastPathComponent.hasPrefix("武功山") { verifyWalker(path, stops: stops) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        var finished = false
        let cues = HikingRecapTimeline(path: path, stops: stops, samples: samples).moments
        print("CUES", cues.map { $0.photo == nil ? $0.title : "photo" })
        if file.lastPathComponent.hasPrefix("Pace-") {
            XCTAssertTrue(cues.contains { $0.symbol == "hare.fill" })
            XCTAssertTrue(cues.contains { $0.symbol == "tortoise.fill" })
        }
        let view = HikingReplayView(path: path, record: record, stops: stops, samples: samples, onFinish: { finished = true })
        let host = UIHostingController(rootView: view.environment(\.scenePhase, .active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        func find(_ v: UIView) -> MKMapView? {
            if let map = v as? MKMapView { return map }
            for child in v.subviews { if let map = find(child) { return map } }
            return nil
        }
        print("TRACK START", file.lastPathComponent, Date().timeIntervalSince1970, path.length)
        try await Task.sleep(for: .milliseconds(350))
        let map = try XCTUnwrap(find(host.view))
        let ink = try XCTUnwrap(map.subviews.compactMap { $0 as? ReplayRouteInk }.first)
        let walker = try XCTUnwrap(map.subviews.flatMap(\.subviews).first { $0 is HikingReplayWalker })
        let pins = try XCTUnwrap(map.subviews.first { $0.accessibilityIdentifier == "completed.foregroundPins" })
        XCTAssertGreaterThan(try XCTUnwrap(map.subviews.firstIndex(of: pins)), try XCTUnwrap(map.subviews.firstIndex(of: ink)))
        var sawPin = false, sawPhoto = false, sawSign = false
        var previous = 0.0, minWidth = Double.infinity, maxOffset = 0.0
        let full = map.convert(map.bounds, to: window)
        XCTAssertEqual(full.minY, window.bounds.minY, accuracy: 1)
        XCTAssertEqual(full.maxY, window.bounds.maxY, accuracy: 1)
        for _ in 0..<270 {
            try await Task.sleep(for: .milliseconds(100))
            if finished { break }
            sawPin = sawPin || pins.subviews.contains { !$0.isHidden && $0.accessibilityIdentifier == "completed.routePin" }
            sawPhoto = sawPhoto || pins.subviews.contains { !$0.isHidden && $0.accessibilityIdentifier == "completed.photoPin" }
            if let sign = map.subviews.first(where: { $0.accessibilityIdentifier == "completed.replayMoment" }), sign.alpha > 0.8 {
                sawSign = true
                XCTAssertLessThan(sign.frame.maxY, try XCTUnwrap(walker.superview).center.y)
            }
            XCTAssertGreaterThanOrEqual(ink.progress, previous)
            previous = ink.progress
            minWidth = min(minWidth, map.visibleMapRect.width)
            if (0.18...0.90).contains(ink.progress) {
                let feet = try XCTUnwrap(walker.superview).center
                maxOffset = max(maxOffset, abs(feet.x / map.bounds.width - 0.5))
                XCTAssertTrue(map.bounds.insetBy(dx: 32, dy: 84).contains(feet))
            }
        }
        print("TRACK END", file.lastPathComponent, Date().timeIntervalSince1970, map.visibleMapRect.width / minWidth, maxOffset)
        XCTAssertTrue(finished)
        XCTAssertTrue(sawPin)
        if stops.contains(where: { $0.photo != nil }) { XCTAssertTrue(sawPhoto) }
        if stops.isEmpty || stops.contains(where: { $0.photo == nil }) { XCTAssertTrue(sawSign) }
        XCTAssertLessThan(maxOffset, 0.25)
        XCTAssertEqual(ink.progress, 1, accuracy: 0.001)
        XCTAssertGreaterThan(map.visibleMapRect.width, minWidth * 2)
        XCTAssertTrue(map.visibleMapRect.contains(ink.extent))
    }
    #endif
}

extension HikingReplayTests {
    func testCrewTimelineGapsAndPartialFinish() throws {
        let data = [[0.0,0,0,0,0],[10,0,0.0001,0,0],[20,0,0.0001,0,0],
                    [40,0,0.0003,0,0],[240,0,0.0008,0,1],[260,0,0.0009,0,1]]
        let one = try XCTUnwrap(CrewTrack(item: .init(id: UUID(), name: "A", look: TrailLook(),
                                                      version: 1, finished: false, points: data, markers: [])))
        XCTAssertFalse(one.state(at: -1).visible)
        XCTAssertEqual(one.state(at: 15).speed, 0)
        XCTAssertFalse(one.state(at: 120).visible)
        XCTAssertFalse(one.state(at: 261).visible)
        XCTAssertEqual(one.state(at: 260).progress, 1, accuracy: 0.0001)
        let story = CrewTimeline(tracks: [one])
        XCTAssertEqual(story.span, 60)
        XCTAssertEqual(story.frame(story.walk / 2).time, 30, accuracy: 0.001)
    }

    @MainActor func testCrewMapAndSharedClock() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "crew.jpg")
        try XCTUnwrap(UIImage(named: "HikingHomeHero")?.jpegData(compressionQuality: 0.8)).write(to: url)
        let base = URL(string: "https://example.invalid")!
        let token = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base, keychainService: UUID().uuidString)
        let backend = HikingOSSBackend(baseURL: base, accountID: 7, tokens: token)
        let sync = try XCTUnwrap(CrewReplaySync(id: UUID().uuidString, api: backend, root: root))
        let photo = UUID()
        var tracks = [CrewTrack]()
        for (n,name) in ["我","阿远","小满","白露"].enumerated() {
            var points = [[Double]]()
            for i in 0...120 {
                let t = Double(i) / 120
                let phase = t + [0,0.005,0.086,-0.09][n] * sin(t * .pi)
                let lat = 22.407 + 0.009 * phase
                var lon = 114.36 + 0.001 * sin(phase * 8)
                if n == 3 { lon -= 0.001 * max(0,sin(phase * 5)) }
                // Distinct profiles make accidental switches to a teammate visible in the captures.
                let hill = 115 * pow(sin(phase * .pi), 2) + 5 * sin(phase * 32)
                let altitude = n == 0 ? 60 + hill : 60 + phase * 140
                points.append([1000 + Double(i)*8,lat,lon,altitude,0])
            }
            let row = points[50]
            let marker = CrewMarker(title: "山海之间", time: row[0], lat: row[1], lon: row[2], photos: [photo], group: false)
            let item = CrewPage.Item(id: n == 0 ? sync.id : UUID(), name: name, look: TrailLook.presets[n],
                                     version: 1, finished: true, points: points, markers: n == 0 ? [marker] : [])
            tracks.append(try XCTUnwrap(CrewTrack(item: item)))
        }
        let story = CrewTimeline(tracks: tracks)
        let beat = try XCTUnwrap(story.beats.first)
        XCTAssertEqual(story.frame(beat.at + 1).time, story.frame(beat.at + 2).time, accuracy: 0.001)
        XCTAssertGreaterThan(tracks[2].state(at: 1480).progress, tracks[3].state(at: 1480).progress)
        var ended = false
        let view = CrewReplayView(story: story, sync: sync, localPhotos: [photo:url], safe: .init(top: 55,leading: 0,bottom: 32,trailing: 0)) { ended = true }
        let host = UIHostingController(rootView: view.environment(\.scenePhase,.active).ignoresSafeArea())
        window.rootViewController = host
        window.makeKeyAndVisible()
        func find(_ view: UIView) -> CrewCanvas? {
            if let map = view as? CrewCanvas { return map }
            return view.subviews.compactMap(find).first
        }
        for i in 1...25 {
            try await Task.sleep(for: .seconds(1))
            if [4,9,14,22].contains(i) {
                let map = try XCTUnwrap(find(host.view))
                XCTAssertEqual(map.subviews.compactMap { $0 as? ReplayRouteInk }.count, 4)
                XCTAssertEqual(map.subviews.compactMap { $0 as? HikingReplayWalker }.count, 4)
                let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                let shot = XCTAttachment(image: image)
                shot.name = "Crew-\(i)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            if ended { break }
        }
        XCTAssertTrue(ended)
    }
}

extension HikingReplayTests {
    @MainActor func testDenseCrewKeepsSixActorsAndSixBeats() throws {
        let tracks = try (0..<20).map { index -> CrewTrack in
            let lon = 114.0 + Double(index % 2) * 0.003
            let rows = (0...30).map { i -> [Double] in
                [100.0 + Double(i)*5,22 + Double(i)*0.00005,lon,10,0]
            }
            let mark = CrewMarker(title: "pin", time: 104 + Double(index)*7, lat: 22, lon: lon,
                                  photos: index == 18 ? [UUID()] : [], group: false)
            return try XCTUnwrap(CrewTrack(item: .init(id: UUID(), name: "Test", look: TrailLook.presets[index % 4],
                                                        version: 1, finished: true, points: rows, markers: [mark])))
        }
        let story = CrewTimeline(tracks: tracks)
        XCTAssertLessThanOrEqual(story.beats.count,6)
        XCTAssertTrue(story.beats.contains { $0.owner == tracks[18].id })
        let canvas = CrewCanvas(story)
        canvas.frame = CGRect(x: 0,y: 0,width: 390,height: 844)
        canvas.layoutIfNeeded()
        canvas.render(1,focus: nil)
        XCTAssertLessThanOrEqual(canvas.subviews.compactMap { $0 as? HikingReplayWalker }.count,6)
        for i in 1...20 { canvas.render(1 + Double(i)/20,focus: tracks[18].id) }
        XCTAssertTrue(canvas.visibleMapRect.contains(MKMapPoint(tracks[18].path.frame(at: 0.07).coordinate)))
    }
}

extension HikingReplayTests {
    @MainActor func testCrewFingerDownPreparesOfflineAndCancellationKeepsDraft() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        let hike = HikingTrackHeader(activity: "徒步")
        try store.save(hike)
        try store.execute("""
            WITH RECURSIVE seq(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM seq WHERE i<50)
            INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc)
            SELECT ?,0,i+1700000000,32,119+i*0.00001,10,5,3 FROM seq
            """, [.text(hike.id)])
        let base = URL(string: "https://example.invalid")!
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base, keychainService: UUID().uuidString)
        let backend = HikingOSSBackend(baseURL: base, accountID: 7, tokens: auth)
        let key = "crew.v1.\(base.absoluteString).7.\(try XCTUnwrap(UUID(uuidString: hike.id)))"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let consent = CrewGrant(plan: UUID().uuidString, grant: UUID(), look: TrailLook(), since: Date().timeIntervalSince1970)
        UserDefaults.standard.set(try JSONEncoder().encode(consent), forKey: key)
        let sync = try XCTUnwrap(CrewReplaySync(id: hike.id, api: backend, root: root))
        sync.warmup()
        sync.cancelWarmup()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(sync.prepared)
        XCTAssertTrue(sync.active)
        sync.warmup()
        for _ in 0..<50 where sync.prepared == nil { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertEqual(sync.prepared?.fixes.count, 51)
        XCTAssertTrue(sync.peers.isEmpty)
        sync.cancelWarmup()
        XCTAssertNil(sync.grant?.until)
        XCTAssertEqual(try store.segments(for: hike.id).first?.count, 51)
    }
}

extension HikingReplayTests {
    @MainActor func testCrewOwnerSetsTimeCameraAndElevation() throws {
        func track(_ name: String, _ lon: Double, _ start: Double, _ end: Double) throws -> CrewTrack {
            let points = [[start, 22, lon, 100, 0], [end, 22, lon + 0.001, 200, 0]]
            return try XCTUnwrap(CrewTrack(item: .init(id: UUID(), name: name, look: TrailLook(),
                version: 1, finished: true, points: points, markers: [])))
        }
        let owner = try track("我", 114, 100, 160)
        let other = try track("队友", 114.1, 70, 190)
        let story = CrewTimeline(tracks: [owner, other])
        XCTAssertEqual(story.frame(0).time, owner.start)
        XCTAssertEqual(story.frame(story.arrival).time, owner.end)
        let progress = owner.state(at: story.frame(story.walk/2).time).progress
        XCTAssertEqual(try XCTUnwrap(owner.path.frame(at: progress).altitude), 150, accuracy: 0.01)
        let canvas = CrewCanvas(story)
        canvas.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        canvas.layoutIfNeeded()
        for time in [0.0, story.walk/2, story.duration] {
            canvas.render(time, focus: nil)
            XCTAssertTrue(canvas.visibleMapRect.contains(MKMapPoint(owner.path.frame(at: progress).coordinate)))
            XCTAssertFalse(canvas.visibleMapRect.contains(MKMapPoint(other.path.frame(at: progress).coordinate)))
        }
    }
}

extension HikingReplayTests {
    @MainActor func testCrewCompletionWithSimulator() async throws {
        struct Fixture: Decodable {
            let endpoint: URL
            let token, plan: String
            let route: [[Double]]
        }
        let descriptor = URL.cachesDirectory.appendingPathComponent("crew-loopback.json")
        guard FileManager.default.fileExists(atPath: descriptor.path) else {
            throw XCTSkip("Requires the isolated team simulator bridge")
        }
        let data = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: descriptor))
        try FileManager.default.removeItem(at: descriptor)
        guard ["localhost","127.0.0.1"].contains(data.endpoint.host) else { throw HikingOSSFileError.badResponse }
        let claims = try JWTExpParser.parseClaims(data.token)
        let owner = try XCTUnwrap(claims.accountID)
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: data.endpoint,
                                     keychainService: UUID().uuidString)
        await auth.setTokens(.init(accessToken: data.token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        defer { Task { await auth.clearTokens() } }
        let api = HikingOSSBackend(baseURL: data.endpoint, accountID: owner, tokens: auth)
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            try await Task.sleep(for: .milliseconds(400))
            try? FileManager.default.removeItem(at: root)
        }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: owner)
        let hike = HikingTrackHeader(activity: "徒步", seconds: 190, distance: 9910)
        try store.save(hike)
        let session = HikingRecordingSession(storeDirectory: root, initialOwner: owner)
        let files = HikingOSSFiles(api: api, sourceAccount: { owner })
        session.broadcast.context = HikingOSSContext(accountID: owner, files: files, api: api, sourceAccount: { owner })
        let sync = try XCTUnwrap(session.recordingCrew)
        defer { UserDefaults.standard.removeObject(forKey: "crew.v1.\(api.baseURL.absoluteString).\(owner).\(sync.id)") }
        sync.enable(plan: data.plan, look: TrailLook())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let host = UIHostingController(rootView: AnyView(NavigationStack { Text("武功山反穿") }))
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(250))
            sync.fetch()
            if sync.peers.count == 4 && sync.peers.allSatisfy({ $0.version >= 3 }) { break }
        }
        XCTAssertEqual(sync.peers.count, 4)
        XCTAssertTrue(sync.peers.allSatisfy { !$0.finished && $0.version >= 3 })
        let start = try XCTUnwrap(sync.peers.first?.start)
        let duration = try XCTUnwrap(sync.peers.first?.end) - start
        try store.execute("BEGIN")
        for (i,p) in data.route.enumerated() {
            let stamp = start + duration * Double(i) / Double(data.route.count-1)
            try store.execute("INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc) VALUES(?,0,?,?,?,850,5,3)",
                              [.text(hike.id), .number(stamp), .number(p[1]), .number(p[0])])
        }
        try store.execute("COMMIT")
        sync.warmup()
        try await Task.sleep(for: .seconds(3))
        XCTAssertNotNil(sync.prepared)
        let begin = Date()
        let saved = try XCTUnwrap(session.finish())
        let destination = DestinationAPI(baseURL: data.endpoint, accountID: owner, tokens: auth)
        let flow = HikingCompletionFlow(session: session, record: saved, onOpenRecording: {}, onDone: {})
        host.rootView = AnyView(flow.environment(\.destinationAPI, destination).environment(\.scenePhase,.active))
        func find(_ view: UIView) -> CrewCanvas? {
            if let map = view as? CrewCanvas { return map }
            return view.subviews.compactMap(find).first
        }
        for _ in 0..<60 where find(host.view) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let map = try XCTUnwrap(find(host.view))
        let delay = Date().timeIntervalSince(begin)
        XCTAssertLessThan(delay, 1.5)
        XCTAssertEqual(map.subviews.compactMap { $0 as? ReplayRouteInk }.count, 5)
        let metrics = XCTAttachment(string: "Finish to CrewCanvas: \(delay)s, peers: \(sync.peers.count)")
        metrics.lifetime = .keepAlways
        add(metrics)
        try await Task.sleep(for: .seconds(4))
        XCTAssertGreaterThan(map.subviews.compactMap { $0 as? HikingReplayWalker }.filter { !$0.isHidden }.count, 1)
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = "Crew-Wugong"
        shot.lifetime = .keepAlways
        add(shot)
        for _ in 0..<35 where sync.peers.contains(where: { !$0.finished }) {
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertEqual(sync.peers.filter(\.finished).count, 4)
        host.rootView = AnyView(EmptyView())
        sync.invalidate()
        try await Task.sleep(for: .milliseconds(200))
    }
}

extension HikingReplayTests {
    func testCrewSQLiteDeltaAndRevocation() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CrewReplayCache.shared
        let id = UUID()
        let initial = CrewPage.Item(id: id, name: "A", look: TrailLook(), version: 1, finished: false,
                                    points: [[1,27,114,0,0],[2,27,114.0001,10,0]], markers: [])
        let expiry = Date().timeIntervalSince1970 + 300
        try await cache.save(root, "a", items: [initial], expires: expiry)
        let other = try await cache.load(root, "b")
        XCTAssertTrue(other.isEmpty)
        let stored = try await cache.load(root, "a")
        let delta = CrewPage.Item(id: id, name: "A", look: initial.look, version: 2, finished: true,
                                  points: [[3,27,114.0002,20,0]], base: 1, markers: [])
        let response = CrewPage(active: true, look: nil, items: [delta])
        XCTAssertThrowsError(try CrewPage.merge(response, into: [], tracks: []))
        let (rows,tracks) = try CrewPage.merge(response, into: stored, tracks: [])
        XCTAssertEqual(tracks.first?.fixes.count, 3)
        XCTAssertTrue(tracks.first?.finished == true)
        try await cache.save(root, "a", items: rows, expires: expiry)
        let merged = try await cache.load(root, "a")
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.points?.count, 3)
        let revoked = CrewPage(active: false, look: nil, items: [])
        let cleared = try CrewPage.merge(revoked, into: merged, tracks: tracks)
        XCTAssertTrue(cleared.1.isEmpty)
        try await cache.save(root, "a", items: cleared.0, expires: expiry)
        let empty = try await cache.load(root, "a")
        XCTAssertTrue(empty.isEmpty)
        try await cache.save(root, "a", items: [initial], expires: 1)
        let expired = try await cache.load(root, "a")
        XCTAssertTrue(expired.isEmpty)
    }
}

#if targetEnvironment(simulator)
extension HikingReplayTests {
    @MainActor func testThreeDeviceRecording() async throws {
        struct Fixture: Decodable {
            let endpoint: URL
            let token, plan: String
            let slot: Int
        }
        let descriptor = URL.cachesDirectory.appendingPathComponent("crew-device.json")
        guard FileManager.default.fileExists(atPath: descriptor.path) else {
            throw XCTSkip("Requires three paired simulator devices")
        }
        let data = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: descriptor))
        try FileManager.default.removeItem(at: descriptor)
        guard ["localhost","127.0.0.1"].contains(data.endpoint.host) else { throw HikingOSSFileError.badResponse }
        let claims = try JWTExpParser.parseClaims(data.token)
        let owner = try XCTUnwrap(claims.accountID)
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: data.endpoint,
                                     keychainService: UUID().uuidString)
        await auth.setTokens(.init(accessToken: data.token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        defer { Task { await auth.clearTokens() } }
        let api = HikingOSSBackend(baseURL: data.endpoint, accountID: owner, tokens: auth)
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            try await Task.sleep(for: .milliseconds(400))
            try? FileManager.default.removeItem(at: root)
        }
        let session = HikingRecordingSession(storeDirectory: root, initialOwner: owner)
        let store = try XCTUnwrap(session.store)
        try store.activateSyncOwner(owner, includeExisting: false)
        let files = HikingOSSFiles(api: api, sourceAccount: { owner })
        let context = HikingOSSContext(accountID: owner, files: files, api: api, sourceAccount: { owner })
        session.broadcast.context = context
        let uploader = HikingPhotoUploader(context: context, store: store, canSyncAll: { true },
            wifiOnly: { false }, changed: {}, wake: {}, completed: {})
        defer { uploader.stop() }
        session.livePhotoDidSave = { uploader.drain() }
        session.start()
        let sync = try XCTUnwrap(session.recordingCrew, session.locationMessage ?? "No recording")
        defer { UserDefaults.standard.removeObject(forKey: "crew.v1.\(api.baseURL.absoluteString).\(owner).\(sync.id)") }
        sync.enable(plan: data.plan, look: TrailLook(coat: data.slot, style: data.slot))
        sync.includePhotos(true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let host = UIHostingController(rootView: AnyView(NavigationStack { Text("武功山反穿") }))
        window.rootViewController = host
        window.makeKeyAndVisible()
        for second in 1...(83 + 4 * data.slot) {
            try await Task.sleep(for: .seconds(1))
            if second == 15 + 9 * data.slot {
                let fix = try XCTUnwrap(session.location)
                XCTAssertLessThan(abs(fix.coordinate.latitude - 27.5), 1)
                let image = try XCTUnwrap(UIImage(named: "HikingHomeHero"))
                try session.addWaypoint(title: "山脊", note: "", symbol: "camera", location: fix,
                                        photo: XCTUnwrap(image.jpegData(compressionQuality: 0.75)))
            }
            if second == 34 {
                try session.addWaypoint(title: "观景点", note: "", symbol: "flag", location: XCTUnwrap(session.location), photo: nil)
            }
        }
        XCTAssertGreaterThan(session.pointCount, 5)
        let photos = try store.photoTransfers(owner: owner, activity: sync.localID)
        XCTAssertEqual(photos.compactMap(\.remoteID).count, 1)
        session.pause()
        sync.warmup()
        try await Task.sleep(for: .seconds(3))
        XCTAssertNotNil(sync.prepared)
        XCTAssertEqual(sync.peers.count, 2)
        XCTAssertTrue(sync.peers.allSatisfy { $0.markers.count == 2 })
        let begin = Date()
        let saved = try XCTUnwrap(session.finish())
        let destination = DestinationAPI(baseURL: data.endpoint, accountID: owner, tokens: auth)
        let flow = HikingCompletionFlow(session: session, record: saved, onOpenRecording: {}, onDone: {})
        host.rootView = AnyView(flow.environment(\.destinationAPI, destination).environment(\.scenePhase,.active))
        func find(_ view: UIView) -> CrewCanvas? {
            if let map = view as? CrewCanvas { return map }
            return view.subviews.compactMap(find).first
        }
        for _ in 0..<60 where find(host.view) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let map = try XCTUnwrap(find(host.view))
        let delay = Date().timeIntervalSince(begin)
        XCTAssertLessThan(delay, 1.5)
        XCTAssertEqual(map.subviews.compactMap { $0 as? ReplayRouteInk }.count, 3)
        print("CREW_METRICS", owner, sync.id, saved.pointCount, delay, sync.peers.count)
        let metrics = XCTAttachment(string: "Finish to CrewCanvas: \(delay)s, peers: \(sync.peers.count)")
        metrics.lifetime = .keepAlways
        add(metrics)
        try await Task.sleep(for: .seconds(4))
        XCTAssertGreaterThan(map.subviews.compactMap { $0 as? HikingReplayWalker }.filter { !$0.isHidden }.count, 1)
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = "Crew-Wugong"
        shot.lifetime = .keepAlways
        add(shot)
        try image.pngData()?.write(to: URL.cachesDirectory.appendingPathComponent("crew-evidence.png"))
        for _ in 0..<20 where sync.peers.filter(\.finished).count != 2 {
            try await Task.sleep(for: .seconds(1))
            sync.fetch()
        }
        XCTAssertEqual(sync.peers.filter(\.finished).count, 2)
        XCTAssertEqual(sync.grant?.synced, true)
        try await Task.sleep(for: .seconds(20))
        host.rootView = AnyView(EmptyView())
        sync.invalidate()
        try await Task.sleep(for: .milliseconds(200))
    }
}

#endif

extension HikingReplayTests {
    @MainActor func testLoadsOnlySelectedPhotoNearItsBeat() throws {
        let owner = UUID(), selected = UUID()
        let marker = CrewMarker(title: "山顶", time: 1050, lat: 27, lon: 114, photos: [selected, UUID()], group: false)
        let track = try XCTUnwrap(CrewTrack(item: .init(id: owner, name: "A", look: TrailLook(),
            version: 1, finished: true, points: [[1000,27,114,0,0],[1100,27,114.003,100,0]], markers: [marker])))
        let story = CrewTimeline(tracks: [track])
        let beat = try XCTUnwrap(story.beats.first)
        XCTAssertNil(story.photoToLoad(at: 0))
        XCTAssertEqual(story.photoToLoad(at: beat.at - 1), .init(owner: owner, id: selected))
        XCTAssertNil(story.photoToLoad(at: beat.at + beat.hold + 0.1))
    }
}
