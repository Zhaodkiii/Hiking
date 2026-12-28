import UIKit
import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingRoutePublicationTests: XCTestCase {
    func testGPXKeepsTrackBreaksAndUsesLongitudeFirst() async throws {
        let result = try await HikingPublicationGPX.restore("""
        <gpx xmlns="http://www.topografix.com/GPX/1/1"><trk>
          <trkseg><trkpt lat="27" lon="114"/><trkpt lat="27.1" lon="114.1"/></trkseg>
          <trkseg><trkpt lat="27.3" lon="114.3"/><trkpt lat="27.4" lon="114.4"/></trkseg>
        </trk></gpx>
        """)
        XCTAssertEqual(result.segments, [[[114, 27], [114.1, 27.1]], [[114.3, 27.3], [114.4, 27.4]]])
    }

    func testGPXRejectsAnInvalidIntermediateCoordinate() async throws {
        let text = """
        <gpx><rte>
          <rtept lat="27" lon="114"/><rtept lat="127" lon="114.1"/><rtept lat="27.2" lon="114.2"/>
        </rte></gpx>
        """
        do {
            _ = try await HikingPublicationGPX.restore(text)
            XCTFail("Expected invalid GPX")
        } catch HikingPublicationGPX.SourceError.invalid {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

extension HikingRoutePublicationTests {
    @MainActor func testPrivacyCroppingNeverJoinsGaps() {
        let path = PublicationPath([
            [.init(latitude:31,longitude:117),.init(latitude:31,longitude:117.012)],
            [.init(latitude:32,longitude:118),.init(latitude:32,longitude:118.012)]
        ])
        XCTAssertEqual(HikingRoutePublicationInput().trimStartM, 0)
        XCTAssertEqual(HikingRoutePublicationInput().trimEndM, 0)
        let clipped=path.cropped(start:200,end:200)
        XCTAssertEqual(clipped.count,2)
        XCTAssertEqual( PublicationPath(clipped).length,path.length-400,accuracy:2)
        XCTAssertTrue(path.cropped(start:3000,end:0).isEmpty)
    }

    @MainActor func testLibraryMergesByIdentityNotTitle() throws {
        let activity = UUID(), route = UUID(), version = UUID()
        let data = Data("""
        {"id":"\(route)","version_id":"\(version)","version_no":2,"title":"同名","difficulty":"easy","distance_m":2500,"coverage":"complete","source_activity_id":"\(activity)","status":"published","updated_at_seconds":100}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let owned = try decoder.decode(HikingOwnedRoute.self, from: data)
        let linked = HikingGPXFiles.Entry(id: UUID(), name: "私密原件", digest: "a", bytes: 10, date: .now, system: .wgs84,
                                          sourceActivityID: activity.uuidString.lowercased())
        let other = HikingGPXFiles.Entry(id: UUID(), name: "同名", digest: "b", bytes: 10, date: .now, system: .wgs84)
        let index = HikingLibraryIndex(local: [linked, other], remote: [owned, owned], owner: 42, verified: true)
        XCTAssertEqual(index.entries.count, 2)
        XCTAssertEqual(index.visibility(linked.id), (L10n.usesChinese ? "公开" : "Public"))
        XCTAssertEqual(index.visibility(other.id), (L10n.usesChinese ? "私密" : "Private"))
        let remote = HikingLibraryIndex(local: [other], remote: [owned], owner: 42, verified: true)
        XCTAssertEqual(remote.entries.count, 2)
        XCTAssertEqual(remote.entries.last?.date.timeIntervalSince1970, 100)
        XCTAssertFalse(remote.localIDs.contains(route))
        let offline = HikingLibraryIndex(local: [linked], remote: [], owner: 42, verified: false)
        XCTAssertEqual(offline.visibility(linked.id), (L10n.usesChinese ? "待核实" : "Unconfirmed"))
    }

    @MainActor func testPrivateOwnerMetadataAndDraftIsolation() throws {
        let activity = UUID(), route = UUID(), version = UUID()
        let data = Data("""
        {"id":"\(route)","version_id":"\(version)","version_no":2,"title":"测试","difficulty":"easy","distance_m":2500,"coverage":"partial","source_activity_id":"\(activity)","operator_locked":false,"status":"withdrawn","trim":[200,125]}
        """.utf8)
        let decoder=JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let owned=try decoder.decode(HikingOwnedRoute.self,from:data)
        XCTAssertEqual(owned.sourceActivityId,activity)
        XCTAssertTrue(owned.published.withdrawn)
        XCTAssertEqual(owned.trim,[200,125])
        XCTAssertEqual(owned.published.versionID,version.uuidString)
    }
}

extension HikingRoutePublicationTests {
    @MainActor func testQueuedIntentSurvivesRestartAndIsAccountIsolated() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let author = HikingPublicationOutbox(account: 41, root: folder)
        let visitor = HikingPublicationOutbox(account: 42, root: folder)
        let activity = UUID(), key = UUID()
        var input = HikingRoutePublicationInput()
        input.title = "测试线路"
        let intent = HikingPublicationIntent(account: 41, activityID: activity, key: key, title: input.title,
                                             phase: .waitingSync, input: input, localRevision: 4, sourceRevision: 3)
        try author.save(intent)
        XCTAssertTrue(try visitor.all().isEmpty)
        XCTAssertThrowsError(try visitor.save(intent))
        let reopened = HikingPublicationOutbox(account: 41, root: folder)
        var read = try XCTUnwrap(reopened.all()[activity])
        XCTAssertEqual(read.key, key)
        XCTAssertEqual(read.input, input)
        XCTAssertEqual(read.sourceRevision, 3)
        XCTAssertTrue(read.canDiscardLocally)
        read.phase = .prepared
        XCTAssertTrue(read.canDiscardLocally)
        read.hasAttemptedSubmission = true
        XCTAssertFalse(read.canDiscardLocally)
        read.phase = .cancelling
        try reopened.save(read)
        XCTAssertEqual(try author.all()[activity]?.phase, .cancelling)
        try reopened.remove(activity)
        XCTAssertTrue(try author.all().isEmpty)
    }

    @MainActor func testExpectedRevisionAccountsForEarlierFrozenUploadAndTrackReplacement() {
        XCTAssertEqual(HikingPublicationIntent.targetRevision(server: 2, local: 3, acknowledged: 3, frozen: 3), 2)
        XCTAssertEqual(HikingPublicationIntent.targetRevision(server: 2, local: 4, acknowledged: 3, frozen: nil), 3)
        XCTAssertEqual(HikingPublicationIntent.targetRevision(server: 2, local: 4, acknowledged: 3, frozen: 4), 3)
        XCTAssertEqual(HikingPublicationIntent.targetRevision(server: 2, local: 5, acknowledged: 3, frozen: 4), 4)
        let a = CLLocationCoordinate2D(latitude: 31, longitude: 117)
        let b = CLLocationCoordinate2D(latitude: 31, longitude: 117.1)
        XCTAssertNotEqual(HikingLocalPublication.digest([[a, b]]), HikingLocalPublication.digest([[b, a]]))
        XCTAssertNotEqual(HikingLocalPublication.digest([[a, b]]), HikingLocalPublication.digest([[a], [b]]))
    }

    @MainActor func testFullLocalPreviewIncludesThirteenthPhotoAndHundredAndFirstMarker() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = HikingRecordingSession(storeDirectory: folder)
        let store = try XCTUnwrap(session.store)
        var header = HikingTrackHeader(activity: "测试")
        try store.save(header)
        let photo = try XCTUnwrap(UIGraphicsImageRenderer(size: .init(width: 8, height: 8))
            .image { _ in UIColor.green.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
            .jpegData(compressionQuality: 0.8))
        for index in 0..<101 {
            let coordinate = CLLocation(latitude: 31, longitude: index == 0 ? 117 : 117.01)
            _ = try store.addWaypoint(to: header.id, title: "位置\(index)", note: "", symbol: "mappin",
                                      location: coordinate, photo: index < 13 ? photo : nil)
        }
        header.endedAt = Date()
        try store.save(header)
        let record = try XCTUnwrap(store.records(matching: header.id).first)
        let lines: [[CLLocationCoordinate2D]] = [[.init(latitude: 31, longitude: 117),
                                                   .init(latitude: 31, longitude: 117.02)]]
        let local = try HikingLocalPublication(record: record, session: session, lines: lines, state: nil)
        var input = HikingRoutePublicationInput()
        input.destinationId = UUID().uuidString
        let full = try local.preview(input)
        XCTAssertEqual(full.waypoints.count, 101)
        XCTAssertEqual(full.photos.count, 13)
        input.trimStartM = 200
        let trimmed = try local.preview(input)
        XCTAssertEqual(trimmed.waypoints.count, 100)
        XCTAssertEqual(trimmed.photos.count, 12)
        XCTAssertNotEqual(HikingPublicationScope(full), HikingPublicationScope(trimmed))
        XCTAssertTrue(Set(trimmed.photos.compactMap(\.waypointId)).isSubset(of: Set(trimmed.waypoints.map(\.id))))
    }
}

extension HikingRoutePublicationTests {
    @MainActor func testFiveMarkerEightPhotoPreviewHidesMarkerPairAndPositionedAlbumImage() throws {
        let ids = (0..<5).map { _ in UUID() }
        let points = ids.enumerated().map { index, id in
            HikingWaypoint(id: id.uuidString, coordinate: .init(latitude: 0, longitude: Double(index) * 0.002),
                           title: "地点 \(index)", note: "", createdAt: .distantPast, photoURL: nil, symbol: "mappin")
        }
        let path = PublicationPath([[.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 0.01)]],
                                   segmentIDs: ["track"])
        var attachments = [ids[0], ids[0], ids[1]].map {
            HikingPublicationPhotoChoice(id: UUID(), waypointID: $0, title: "", localURL: nil)
        }
        for offset in [99_999, 100_000, 200_000, 500_000, 800_000] {
            attachments.append(.init(id: UUID(), waypointID: nil, title: "", localURL: nil,
                                     segmentID: "track", offsetMM: offset))
        }
        let repeated = HikingPublicationPhotoChoice(id: attachments[0].id, waypointID: nil, title: "", localURL: nil)
        let activity = UUID()
        func source(_ images: [HikingPublicationPhotoChoice]) -> HikingLocalPublication {
            HikingLocalPublication(source: activity, path: path, points: points,
                                   photos: HikingLocalPublication.uniquePhotos(images), revision: 1, remoteRevision: 0)
        }
        var input = HikingRoutePublicationInput()
        input.destinationId = UUID().uuidString
        let local = source([repeated] + attachments)
        let all = try local.preview(input)
        XCTAssertEqual(all.waypoints.count, 5)
        XCTAssertEqual(all.photos.count, 8)
        input.trimStartM = 100
        let trimmed = try local.preview(input)
        XCTAssertEqual(trimmed.waypoints.count, 4)
        XCTAssertEqual(trimmed.photos.count, 5)
        XCTAssertEqual(Set(trimmed.photos.map(\.id)), Set([attachments[2].id] + attachments[4...].map(\.id)))
        XCTAssertEqual(trimmed.photos.compactMap(\.waypointId), [ids[1]])
        XCTAssertEqual(HikingPublicationScope(all).changes(to: HikingPublicationScope(trimmed)),
                       (L10n.usesChinese ? "标记点新增 0 个，移除 1 个。照片新增 0 张，移除 3 张。" : "Markers added: 0, removed: 1. Photos added: 0, removed: 3."))
        let unknown = HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: "", localURL: nil)
        XCTAssertThrowsError(try source(attachments + [unknown]).preview(input)) { error in
            guard case DestinationAPIError.http(422, "ROUTE_PHOTO_POSITION_REQUIRED") = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
        let withUnknown = source(attachments + [unknown])
        input.confirmedUnlocatedPhotoIds = [UUID().uuidString.lowercased()]
        XCTAssertThrowsError(try withUnknown.preview(input))
        input.confirmedUnlocatedPhotoIds = [unknown.id.uuidString.lowercased()]
        let confirmed = try withUnknown.preview(input)
        XCTAssertEqual(confirmed.photos.map(\.id), trimmed.photos.map(\.id) + [unknown.id])
        input.trimStartM = 0
        XCTAssertThrowsError(try withUnknown.preview(input))
        input.confirmedUnlocatedPhotoIds = nil
        XCTAssertEqual(try withUnknown.preview(input).photos.count, 9)
        let tooMany = (0...1_000).map { _ in
            HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: "", localURL: nil)
        }
        XCTAssertThrowsError(try source(tooMany).preview(input))
    }

    @MainActor func testSegmentOffsetsAndDateLineDoNotBridgeGaps() {
        let path = PublicationPath([
            [.init(latitude: 0, longitude: 179.99), .init(latitude: 0, longitude: 180),
             .init(latitude: 0, longitude: -180), .init(latitude: 0, longitude: -179.99)],
            [.init(latitude: 31, longitude: 31)],
            [.init(latitude: 0, longitude: 117), .init(latitude: 0, longitude: 117.01)]
        ], segmentIDs: ["first", "one", "last"])
        XCTAssertEqual(path.lines.count, 3)
        XCTAssertEqual(path.length, 3335.8524, accuracy: 0.001)
        XCTAssertEqual(path.includes(segment: "first", offsetMM: 100_000, start: 100, end: 100), true)
        XCTAssertEqual(path.includes(segment: "last", offsetMM: 0, start: 100, end: 100), true)
        XCTAssertEqual(path.includes(segment: "last", offsetMM: 1_011_951, start: 100, end: 100), true)
        XCTAssertEqual(path.includes(segment: "last", offsetMM: 1_011_952, start: 100, end: 100), false)
        XCTAssertNil(path.includes(segment: "unknown", offsetMM: 1, start: 10, end: 10))
        XCTAssertNil(path.includes(segment: "last", offsetMM: -1, start: 10, end: 10))
    }

    @MainActor func testPhoneBuildsPrivateCropAndReadableOfflineManifest() async throws {
        let destination = UUID(), key = UUID()
        var input = HikingRoutePublicationInput()
        input.destinationId = destination.uuidString
        input.title = "测试线路"
        input.includeGPXWaypoints = true
        input.trimStartM = 200
        input.trimEndM = 100
        let gpx = """
        <gpx xmlns="http://www.topografix.com/GPX/1/1">
        <wpt lat="0" lon="0"><name>PRIVATE</name></wpt>
        <wpt lat="0" lon="0.005"><name>water</name></wpt>
        <trk><trkseg><trkpt lat="0" lon="0"><ele>700</ele></trkpt>
        <trkpt lat="0" lon="0.005"><ele>100</ele></trkpt>
        <trkpt lat="0" lon="0.008"><ele>130</ele></trkpt>
        <trkpt lat="0" lon="0.01"><ele>900</ele></trkpt></trkseg></trk></gpx>
        """
        input.gpx = gpx
        let source = try await RouteGPXSource.prepare(gpx, input: input)
        XCTAssertEqual(source.markers.map(\.name), ["water"])
        let preview = HikingRoutePublicationPreview(previewId: UUID(), expiresAt: "",
            geometry: .preview(source.lines), distanceM: source.length, waypoints: [], photos: [],
            title: input.title, destinationId: destination, warnings: [], destinationName: nil,
            sourceActivityId: nil)
        let root = FileManager.default.temporaryDirectory.appending(path: key.uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let package = try await RouteClientPackage.build(key: key, folder: root, input: input, preview: preview,
            previous: nil, revision: nil, samples: RouteGPXSource.samples(gpx), photos: [:])
        XCTAssertEqual(package.files.count, 3)
        XCTAssertEqual(package.route.elevationProfile.first?.map(\.altitudeM), [100, 130])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func bytes(_ name: String) throws -> Data {
            let file = try XCTUnwrap(package.files.first { $0.role == name })
            let data = try Data(contentsOf: root.appending(path: file.fileId))
            XCTAssertEqual(HikingImageDecoder.digest(data), file.sha256)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE"))
            return data
        }
        let manifest = try decoder.decode(HikingOfflineManifest.self, from: bytes("manifest"))
        try manifest.validate(for: XCTUnwrap(HikingOfflineRouteKey(route: manifest.route)))
        try decoder.decode(HikingOfflineWaypoints.self, from: bytes("waypoints")).validate(manifest)
        let geometry = try decoder.decode(HikingGeometry.self, from: bytes("track"))
        XCTAssertGreaterThan(try XCTUnwrap(geometry.lines.first?.first?.longitude), 0)
        XCTAssertLessThan(try XCTUnwrap(geometry.lines.first?.last?.longitude), 0.01)
        let resumed = try await RouteClientPackage.read(root, key: key)
        XCTAssertEqual(resumed?.route.versionId, package.route.versionId)
    }

    @MainActor func testCancellationAfterPublishIsDurable() throws {
        let version = UUID().uuidString
        let item = HikingPublicationIntent(account: 10, activityID: UUID(), key: UUID(), title: "线路",
            phase: .publishedBeforeCancel, result: .init(routeID: UUID().uuidString, versionID: version, versionNo: 2))
        let saved = try JSONDecoder().decode(HikingPublicationIntent.self, from: JSONEncoder().encode(item))
        XCTAssertFalse(saved.needsWork)
        XCTAssertEqual(saved.result?.versionID, version)
    }
}
