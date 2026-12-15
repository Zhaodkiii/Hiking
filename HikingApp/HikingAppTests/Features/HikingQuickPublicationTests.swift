import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingQuickPublicationTests: XCTestCase {
    @MainActor private func source(_ offsets: [(Double, Double)], name: String = "徒步", ascent: Double = 0,
                                   photos: [HikingPublicationPhotoChoice] = []) -> (HikingSavedRecord, HikingLocalPublication) {
        let id = UUID()
        let path = PublicationPath([offsets.map { CLLocationCoordinate2D(latitude: 27 + $0.0, longitude: 114 + $0.1) }])
        let record = HikingSavedRecord(id: id.uuidString, activity: name, startedAt: Date(), endedAt: Date(),
                                       seconds: 3600, distanceMeters: path.length, ascentMeters: ascent,
                                       descentMeters: 0, pointCount: offsets.count, hasElevation: ascent > 0)
        return (record, HikingLocalPublication(source: id, path: path, points: [], photos: photos,
                                               revision: 3, remoteRevision: 2))
    }

    @MainActor func testDetectReturnLoopAndOpenTracks() {
        let destination = HikingActivityDestination(id: UUID().uuidString, name: "武功山")
        let (record, back) = source([(0,0), (0,0.01), (0,0)], ascent: 600)
        let trip = HikingQuickPublication.suggest(record: record, local: back, destination: destination)
        XCTAssertEqual(trip.routeType, "out_and_back")
        XCTAssertEqual(trip.title, "武功山往返")
        XCTAssertEqual(trip.difficulty, "moderate")
        XCTAssertEqual(trip.estimatedDurationMinutes, 60)
        XCTAssertEqual(trip.coverage, "complete")
        XCTAssertEqual(trip.trimStartM, 0)
        XCTAssertEqual(trip.trimEndM, 0)
        let (second, loop) = source([(0,0), (0,0.01), (0.01,0.01), (0.01,0), (0,0)])
        let circular = HikingQuickPublication.suggest(record: second, local: loop, destination: destination)
        XCTAssertEqual(circular.routeType, "loop")
        XCTAssertEqual(circular.title, "武功山环线")
        let (third, oneWay) = source([(0,0), (0,0.01)], name: "自定义标题")
        let open = HikingQuickPublication.suggest(record: third, local: oneWay, destination: destination)
        XCTAssertEqual(open.routeType, "point_to_point")
        XCTAssertEqual(open.title, "自定义标题")
        XCTAssertEqual(open.difficulty, "easy")
    }

    @MainActor func testTrimRequiresExactConfirmationAndPreservesTitle() throws {
        let photo = HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: "无定位", localURL: nil)
        let (record, local) = source([(0,0), (0,0.02)], photos: [photo])
        var fields = HikingQuickPublication.suggest(record: record, local: local, destination: nil)
        let full = try HikingQuickPublication.prepare(&fields, local: local, record: record)
        XCTAssertEqual(full.photos.map(\.id), [photo.id])
        fields.title = "  自选线路  "
        fields.trimStartM = Int(local.path.length / 2)
        for invalid in [[], [UUID().uuidString.lowercased()]] {
            fields.confirmedUnlocatedPhotoIds = invalid
            XCTAssertThrowsError(try HikingQuickPublication.prepare(&fields, local: local, record: record)) {
                guard case HikingQuickPublication.Failure.unlocated = $0 else { return XCTFail("应要求核对无定位照片") }
            }
        }
        fields.confirmedUnlocatedPhotoIds = [photo.id.uuidString.lowercased()]
        let visible = try HikingQuickPublication.prepare(&fields, local: local, record: record)
        XCTAssertEqual(visible.title, "自选线路")
        XCTAssertEqual(visible.photos.map(\.id), [photo.id])
        XCTAssertEqual(fields.coverage, "partial")
        XCTAssertEqual(fields.estimatedDurationMinutes, 30)
    }

    @MainActor func testUploadCompletionDoesNotExpandApprovedScope() {
        let (record, shown) = source([(0,0), (0,0.02)])
        let current = HikingLocalPublication(source: shown.source, path: shown.path, points: [],
                                             photos: [], revision: shown.revision, remoteRevision: 3)
        XCTAssertTrue(HikingQuickPublication.unchanged(shown, current))
        let photo = HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: record.activity, localURL: nil)
        let expanded = HikingLocalPublication(source: shown.source, path: shown.path, points: [],
                                              photos: [photo], revision: shown.revision, remoteRevision: 3)
        XCTAssertFalse(HikingQuickPublication.unchanged(shown, expanded))
    }

    @MainActor func testOfflineIntentBindsOnlyOnceAfterRecovery() throws {
        let photo = HikingPublicationPhotoChoice(id: UUID(), waypointID: nil, title: "途中", localURL: nil)
        let (record, local) = source([(0,0), (0,0.02)], photos: [photo])
        var fields = HikingQuickPublication.suggest(record: record, local: local, destination: nil)
        let preview = try HikingQuickPublication.prepare(&fields, local: local, record: record)
        XCTAssertNil(preview.destinationId)
        let intent = HikingPublicationIntent(account: 9, activityID: local.source, key: UUID(), title: fields.title,
                                             phase: .waitingSync, input: fields, scope: HikingPublicationScope(preview))
        var restored = try JSONDecoder().decode(HikingPublicationIntent.self, from: JSONEncoder().encode(intent))
        let id = UUID()
        let data = Data("""
        {"id":"\(id)","name":"武功山","regionCode":"360300","aliases":[],"status":"published","revision":5,"publishedRouteCount":1}
        """.utf8)
        let match = try JSONDecoder().decode(HikingDestination.self, from: data)
        XCTAssertTrue(restored.bindDestination(match))
        XCTAssertEqual(restored.scope?.destination, id)
        XCTAssertEqual(restored.input?.destinationRevision, 5)
        XCTAssertEqual(restored.input?.destinationId, id.uuidString)
        XCTAssertEqual(restored.scope?.photos, intent.scope?.photos)
        XCTAssertEqual(restored.scope?.points, intent.scope?.points)
        XCTAssertEqual(restored.input?.title, fields.title)
        XCTAssertFalse(restored.bindDestination(match))
    }
}

extension HikingQuickPublicationTests {
    @MainActor func testInlineProgressPrioritizesRepairAndCancellationOverConnectivity() {
        var intent = HikingPublicationIntent(account: 1, activityID: UUID(), key: UUID(), title: "环线", phase: .waitingSync)
        let unavailable = HikingPhotoProgress(total: 5, uploaded: 4, failed: 1, waitingForNetwork: true)
        let broken = HikingInlineProgress(intent: intent, photos: unavailable, wifiOnly: false, retrying: true)
        XCTAssertEqual(broken.label, "有 1 张照片需要处理")
        XCTAssertEqual(broken.completed, 4)
        let offline = HikingPhotoProgress(total: 5, uploaded: 3, failed: 0, waitingForNetwork: true)
        XCTAssertEqual(HikingInlineProgress(intent: intent, photos: offline, wifiOnly: true, retrying: true).label, "等待 Wi-Fi")
        intent.phase = .cancelling
        XCTAssertEqual(HikingInlineProgress(intent: intent, photos: unavailable, wifiOnly: false, retrying: true).label,
                       "取消待确认")
    }

    @MainActor func testInlineProgressUsesServerCountsWhenAnotherDeviceIsUploading() {
        let id = UUID()
        let job = HikingPublicationJob(jobId: UUID(), activityId: id, previewId: UUID(), title: "环线",
                                       state: "waiting_source", seq: 3,
                                       progress: .init(uploaded: 4, total: 5, publicPhotos: 0, readyPublicPhotos: 0, publicWaypoints: 0),
                                       retryAfterS: 2, result: nil, error: nil)
        let intent = HikingPublicationIntent(account: 1, activityID: id, key: UUID(), title: job.title,
                                             phase: .accepted, job: job)
        let empty = HikingPhotoProgress(total: 0, uploaded: 0, failed: 0, waitingForNetwork: false)
        let result = HikingInlineProgress(intent: intent, photos: empty, wifiOnly: false, retrying: false)
        XCTAssertEqual(result.total, 5)
        XCTAssertEqual(result.completed, 4)
        XCTAssertEqual(result.label, "等待原设备上传")
    }

    @MainActor func testCompleteUploadsWaitForServerAndRefreshDelayAtSameSequence() {
        for total in [0, 1] {
            let id = UUID()
            var job = HikingPublicationJob(jobId: UUID(), activityId: id, previewId: UUID(), title: "环线",
                state: "waiting_source", seq: 1,
                progress: .init(uploaded: total, total: total, publicPhotos: 0, readyPublicPhotos: 0, publicWaypoints: 0),
                retryAfterS: 3, result: nil, error: nil)
            var intent = HikingPublicationIntent(account: 1, activityID: id, key: UUID(), title: job.title,
                                                 phase: .accepted, job: job)
            XCTAssertEqual(intent.status, "正在确认线路")
            job.processingDelayed = true
            XCTAssertTrue(intent.merge(job))
            XCTAssertFalse(intent.merge(job))
            let photos = HikingPhotoProgress(total: total, uploaded: total, failed: 0, waitingForNetwork: false)
            XCTAssertEqual(HikingInlineProgress(intent: intent, photos: photos, wifiOnly: false, retrying: false).label,
                           "服务器处理延迟")
            job.processingDelayed = false
            XCTAssertTrue(intent.merge(job))
            XCTAssertEqual(intent.status, "正在确认线路")
        }
    }
}
