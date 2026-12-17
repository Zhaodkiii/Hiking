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
        XCTAssertEqual(index.visibility(linked.id), "公开")
        XCTAssertEqual(index.visibility(other.id), "私密")
        let remote = HikingLibraryIndex(local: [other], remote: [owned], owner: 42, verified: true)
        XCTAssertEqual(remote.entries.count, 2)
        XCTAssertEqual(remote.entries.last?.date.timeIntervalSince1970, 100)
        XCTAssertFalse(remote.localIDs.contains(route))
        let offline = HikingLibraryIndex(local: [linked], remote: [], owner: 42, verified: false)
        XCTAssertEqual(offline.visibility(linked.id), "待核实")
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

    @MainActor func testEquivalentPreviewAliasAndDelayedPollingCannotReverseCancellation() throws {
        let activity = UUID(), preview = UUID(), job = UUID()
        func response(_ seq: Int, _ status: String, ownerActivity: UUID? = nil) throws -> HikingPublicationJob {
            let data = Data("""
            {"activity_id":"\(ownerActivity ?? activity)","preview_id":"\(preview)","job_id":"\(job)",
             "title":"测试","state":"\(status)","seq":\(seq),"retry_after_s":3,"result":null,"error":null,
             "progress":{"uploaded":8,"total":8,"public_photos":8,"ready_public_photos":6,"public_waypoints":5}}
            """.utf8)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(HikingPublicationJob.self, from: data)
        }
        var item = HikingPublicationIntent(account: 20, activityID: activity, key: UUID(), title: "测试",
                                           phase: .uncertain, previewID: UUID())
        XCTAssertFalse(try item.merge(response(4, "building", ownerActivity: UUID())))
        XCTAssertTrue(try item.merge(response(4, "building")))
        XCTAssertEqual(item.previewID, preview)
        XCTAssertEqual(item.phase, .accepted)
        XCTAssertEqual(item.job?.progress.readyPublicPhotos, 6)
        XCTAssertFalse(try item.merge(response(4, "waiting_media")))
        XCTAssertEqual(item.job?.state, "building")
        let jobValue = try XCTUnwrap(item.job)
        XCTAssertEqual(HikingPublicationCoordinator.pollDelay(job: jobValue, visible: true, count: 0), 3)
        XCTAssertEqual(HikingPublicationCoordinator.pollDelay(job: jobValue, visible: false, count: 1), 30)
        item.phase = .cancelling
        XCTAssertFalse(try item.merge(response(3, "waiting_media")))
        XCTAssertTrue(try item.merge(response(5, "building")))
        XCTAssertEqual(item.phase, .cancelling)
        XCTAssertTrue(try item.merge(response(6, "cancelled")))
        XCTAssertFalse(try item.merge(response(7, "building")))
        XCTAssertEqual(item.job?.state, "cancelled")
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
    @MainActor func testPendingPublicationScopeMatchesServerAndSurvivesReplay() throws {
        let activity = try XCTUnwrap(UUID(uuidString: "a1000000-0000-4000-8000-000000000001"))
        let snapshot = try XCTUnwrap(UUID(uuidString: "b2000000-0000-4000-8000-000000000002"))
        let destination = try XCTUnwrap(UUID(uuidString: "c3000000-0000-4000-8000-000000000003"))
        let marker = try XCTUnwrap(UUID(uuidString: "d4000000-0000-4000-8000-000000000004"))
        let photo = try XCTUnwrap(UUID(uuidString: "e5000000-0000-4000-8000-000000000005"))
        let preview = HikingRoutePublicationPreview(
            previewId: UUID(), expiresAt: "", geometry: .preview([]), distanceM: 200,
            waypoints: [.init(id: marker, name: "山顶", lon: 117, lat: 31.000001, category: nil, description: nil)],
            photos: [.init(id: photo, waypointId: marker)], title: "山路", destinationId: destination, warnings: [],
            destinationName: nil, sourceActivityId: activity, sourceRevision: nil)
        let scope = HikingPublicationScope(preview)
        var input = HikingRoutePublicationInput()
        input.title = "  山路\n"
        input.destinationId = destination.uuidString
        input.difficulty = "moderate"
        input.routeType = "loop"
        input.coverage = "complete"
        let trackHash = String(repeating: "a", count: 64)
        let hashes = [photo: String(repeating: "b", count: 64)]
        func payload(_ source: HikingRoutePublicationInput, _ photos: [UUID: String]) throws -> HikingPendingPublicationRequest {
            try HikingPendingPublicationRequest(activityID: activity, snapshotID: snapshot, trackSHA256: trackHash,
                                                photoSHA256: photos, input: source, previous: nil, scope: scope)
        }
        let request = try payload(input, hashes)
        XCTAssertEqual(request.scopeHash, "aef4f914c465478af7ed2d0362807627a2183d39e3541f6874b4965b4c967ede")
        XCTAssertThrowsError(try payload(input, [:]))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(request)) as? [String: Any])
        XCTAssertEqual(json["scope_hash"] as? String, request.scopeHash)
        XCTAssertEqual(json["scope_schema"] as? Int, 1)
        XCTAssertEqual(json["snapshot_id"] as? String, snapshot.uuidString.lowercased())
        XCTAssertNil(json["preview_id"])
        XCTAssertNil(json["attachment_ids"])
        XCTAssertNil(json["waypoint_ids"])
        XCTAssertNil(json["confirmed_unlocated_photo_ids"])
        var consent = input
        consent.trimStartM = 50
        let before = try payload(consent, hashes)
        consent.confirmedUnlocatedPhotoIds = [photo.uuidString.lowercased()]
        let after = try payload(consent, hashes)
        XCTAssertNotEqual(before.scopeHash, after.scopeHash)
        XCTAssertEqual(after.scopeHash, "bff89a28d5a530aad09d639b853b76d43991f84e7c62423f39e4137cf9320924")
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(after)) as? [String: Any])
        XCTAssertEqual(encoded["confirmed_unlocated_photo_ids"] as? [String], consent.confirmedUnlocatedPhotoIds)
        input.destinationRevision = 5
        let revised = try payload(input, hashes)
        XCTAssertNotEqual(revised.scopeHash, request.scopeHash)
        input.description = "Cafe\u{301}"
        let nfd = try payload(input, hashes)
        input.description = "Café"
        XCTAssertEqual(try payload(input, hashes).scopeHash, nfd.scopeHash)

        let intent = HikingPublicationIntent(account: 11, activityID: activity, key: UUID(), title: "山路",
                                             phase: .uncertain, previewID: snapshot, pendingRequest: request,
                                             hasAttemptedSubmission: true)
        let restored = try JSONDecoder().decode(HikingPublicationIntent.self, from: JSONEncoder().encode(intent))
        XCTAssertEqual(restored.key, intent.key)
        XCTAssertEqual(restored.pendingRequest, request)
        XCTAssertTrue(restored.hasAttemptedSubmission)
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
                       "标记点新增 0 个，移除 1 个。照片新增 0 张，移除 3 张。")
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

    @MainActor func testRenewedPreviewCannotChangeApproval() {
        let activity = UUID()
        var preview = HikingRoutePublicationPreview(
            previewId: UUID(), expiresAt: "", geometry: .preview([]), distanceM: 200, waypoints: [], photos: [],
            title: "山路", destinationId: UUID(), warnings: [], destinationName: nil, sourceActivityId: activity,
            sourceRevision: 1, scopeHash: "first")
        let intent = HikingPublicationIntent(account: 42, activityID: activity, key: UUID(), title: preview.title,
                                             phase: .waitingSync, localRevision: 1, sourceRevision: 1,
                                             scope: HikingPublicationScope(preview), approvedPreviewHash: "first")
        XCTAssertTrue(intent.matchesApproval(preview))
        preview.scopeHash = "changed"
        XCTAssertFalse(intent.matchesApproval(preview))
        preview.scopeHash = nil
        XCTAssertFalse(intent.matchesApproval(preview))
    }
}

extension HikingRoutePublicationTests {
    @MainActor func testCancellationLosingToPublicationSurvivesRelaunchAndStopsPolling() throws {
        let activity = UUID(), preview = UUID(), version = UUID()
        let job = HikingPublicationJob(
            jobId: UUID(), activityId: activity, previewId: preview, title: "线路", state: "published",
            seq: 9, progress: .init(uploaded: 8, total: 8, publicPhotos: 8, readyPublicPhotos: 8, publicWaypoints: 5),
            retryAfterS: 0, result: .init(routeId: UUID().uuidString, versionId: version.uuidString, versionNo: 2,
                                         publishedAt: "2026-12-15T10:00:00Z"), error: nil)
        var intent = HikingPublicationIntent(account: 10, activityID: activity, key: UUID(), title: job.title,
                                             phase: .cancelling, previewID: preview)
        XCTAssertTrue(intent.merge(job))
        let saved = try JSONDecoder().decode(HikingPublicationIntent.self, from: JSONEncoder().encode(intent))
        XCTAssertEqual(saved.phase, .publishedBeforeCancel)
        XCTAssertFalse(saved.needsPolling)
        XCTAssertEqual(saved.job?.result?.versionId, version.uuidString)
        XCTAssertEqual(HikingPublicationCoordinator.pollDelay(job: job, visible: true, count: 0), 2)
        XCTAssertEqual(HikingPublicationCoordinator.pollDelay(job: job, visible: true, count: 1), 5)
        XCTAssertEqual(HikingPublicationCoordinator.pollDelay(job: job, visible: true, count: 2), 15)
    }
}
