import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingRecordingRouteTests: XCTestCase {
    nonisolated private final class Locations: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    private func point(_ longitude: Double, _ latitude: Double = 0) -> CLLocationCoordinate2D {
        .init(latitude: latitude, longitude: longitude)
    }

    private func fix(_ longitude: Double, _ latitude: Double = 0, accuracy: Double = 5) -> CLLocation {
        .init(coordinate: point(longitude, latitude), altitude: 30,
              horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: .now)
    }

    @MainActor func testRouteShapeAndProgressRespectDirectionAndGaps() throws {
        let line = [point(0), point(0.01)]
        XCTAssertEqual(HikingReferencePath.shapeLabel([line]), "非环线")
        XCTAssertEqual(HikingReferencePath.shapeLabel([line + [point(0.0001)]]), "环线")
        XCTAssertEqual(HikingReferencePath.shapeLabel([line, [point(0.02), point(0)]]), "分段")
        let forward = HikingReferencePath(lines: [line])
        let reverse = HikingReferencePath(lines: HikingReferencePath.oriented([line], reversed: true))
        let progress = try XCTUnwrap(forward.progress(at: fix(0.0025)))
        XCTAssertEqual(progress.fraction, 0.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(reverse.progress(at: fix(0.0025))).fraction, 0.75, accuracy: 0.001)
        XCTAssertEqual(progress.along, 278, accuracy: 2)
    }

    @MainActor func testMarkerUsesAlongTrackDistanceAndNeverCrossesGaps() throws {
        let lines = [[point(0), point(0.01), point(0.01, 0.01)], [point(0.02), point(0.03)]]
        let path = HikingReferencePath(lines: lines, markers: [
            HikingReferenceMarker("下一段", at: point(0.021)),
            HikingReferenceMarker("观景台", at: point(0.01, 0.005))
        ])
        let progress = try XCTUnwrap(path.progress(at: fix(0.005)))
        XCTAssertEqual(progress.marker?.name, "观景台")
        XCTAssertEqual(try XCTUnwrap(progress.markerDistance), 1110, accuracy: 8)
        XCTAssertEqual(progress.remaining, 1662, accuracy: 12)
        XCTAssertTrue(progress.segmented)
        XCTAssertNil(path.progress(at: fix(0.01, 0.008))?.marker)
        XCTAssertNil(path.progress(at: fix(0.015)))
        XCTAssertNil(path.progress(at: fix(0.005, accuracy: 31)))
        let reverse = HikingReferencePath(lines: HikingReferencePath.oriented(lines, reversed: true))
        XCTAssertEqual(try XCTUnwrap(reverse.progress(at: fix(0.005))).remaining, 557, accuracy: 5)
    }

    @MainActor func testAmbiguousCrossingDatelineAndInvalidCoordinates() throws {
        let crossing = HikingReferencePath(lines: [[point(0), point(0.01, 0.01), point(0, 0.01), point(0.01)]])
        let middle = fix(0.005, 0.005)
        XCTAssertTrue(crossing.isAmbiguous(at: middle))
        XCTAssertNil(crossing.progress(at: middle))
        let wrapped = HikingReferencePath(lines: [[point(179.99), point(-179.99)]])
        XCTAssertEqual(try XCTUnwrap(wrapped.progress(at: fix(180))).remaining, 1113, accuracy: 5)
        XCTAssertFalse(HikingReferencePath.isUsable([[point(1), point(1)]]))
        XCTAssertFalse(HikingReferencePath.isUsable([[point(1)], [point(2)]]))
        let malformed = #"{"type":"LineString","coordinates":[[114,27],[114,127],[114.1,27.1]]}"#
        XCTAssertFalse(try JSONDecoder().decode(HikingGeometry.self, from: Data(malformed.utf8)).hasValidReferenceGeometry)
    }

    @MainActor func testReferenceSwitchAndReversePreserveRecordingAndSurvivePause() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = Locations()
        let session = HikingRecordingSession(locationManager: source, storeDirectory: directory)
        let store = try XCTUnwrap(session.store)
        let doc = HikingGPXDocument(tracks: [.init(points: [.init(lat: 0, lon: 0), .init(lat: 0, lon: 0.01)])],
                                    markers: [.init(lat: 0, lon: 0.008, name: "观景台")])
        let first = try doc.reference(name: "A")
        session.start()
        session.locationManager(source, didUpdateLocations: [fix(0.005)])
        let before = try XCTUnwrap(store.unfinished())
        try session.selectGPXReference(first)
        XCTAssertEqual(session.recordingRouteMarker(at: .now)?.name, "观景台")
        XCTAssertNil(session.recordingRouteMarker(at: Date().addingTimeInterval(14)))
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(try store.unfinished()?.id, before.id)
        session.pause()
        let invalid = HikingPublishedReference(id: "invalid", versionId: "x", versionNo: 1, title: "无效",
                                                geometry: .preview([]))
        XCTAssertThrowsError(try session.selectGPXReference(invalid))
        XCTAssertEqual(session.mapReferenceID, first.versionId)
        let second = try doc.reference(name: "B")
        try session.selectGPXReference(second)
        try session.reverseReference()
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.referenceSegments.first?.first?.longitude, 0.01)
        let restored = HikingRecordingSession(locationManager: Locations(), storeDirectory: directory)
        XCTAssertEqual(restored.mapReferenceID, second.versionId)
        XCTAssertEqual(restored.publishedReference?.markers?.first?.name, "观景台")
        XCTAssertTrue(restored.referenceReversed)
        XCTAssertEqual(restored.referenceSegments.first?.first?.longitude, 0.01)
        let counts = restored.segments.map(\.count)
        try restored.applySavedReference(nil)
        XCTAssertNil(restored.mapReferenceID)
        XCTAssertFalse(restored.referenceReversed)
        XCTAssertEqual(restored.phase, .paused)
        XCTAssertEqual(restored.segments.map(\.count), counts)
        XCTAssertEqual(try store.unfinished()?.id, before.id)
        XCTAssertEqual(try store.unfinished()?.distance, before.distance)
    }

    @MainActor func testDistantSwitchAndStopKeepRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = Locations()
        let session = HikingRecordingSession(locationManager: source, storeDirectory: directory)
        let store = try XCTUnwrap(session.store)
        let route = HikingGPXDocument(tracks: [.init(points: [.init(lat: 0, lon: 0), .init(lat: 0, lon: 0.01)])],
                                      markers: [])
        session.start()
        let id = try XCTUnwrap(store.unfinished()?.id)
        session.locationManager(source, didUpdateLocations: [fix(0.005)])
        try session.selectGPXReference(route.reference(name: "近线"))
        XCTAssertEqual(session.deviationStatus, .onRoute)
        let distant = HikingGPXDocument(tracks: [.init(points: [.init(lat: 1, lon: 0), .init(lat: 1, lon: 0.01)])],
                                        markers: [])
        try session.selectGPXReference(distant.reference(name: "远线"))
        guard case .approaching = session.deviationStatus else { return XCTFail("换线应重新判断到达状态") }
        XCTAssertFalse(session.recordingRouteOffCourse(at: .now))
        XCTAssertNil(session.recordingRouteProgress(at: .now))
        try session.applySavedReference(nil)
        XCTAssertNil(session.deviationStatus)
        XCTAssertTrue(session.referenceSegments.isEmpty)
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(try store.unfinished()?.id, id)
        session.pause()
    }
}
