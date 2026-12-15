import Foundation
import XCTest
@testable import HikingApp

/// Uses the loopback fixture for an incomplete snapshot or an explicitly configured test activity.
nonisolated final class HikingRoutePublicationEndToEndTests: XCTestCase {
    @MainActor func testPublishAllActivityContentAndWithdraw() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["HIKING_ROUTES_E2E_URL"].flatMap(URL.init(string:)),
              let token = env["HIKING_ROUTES_E2E_AUTHOR_TOKEN"],
              let activityID = env["HIKING_ROUTES_E2E_ACTIVITY"].flatMap(UUID.init(uuidString:)),
              let destinationID = env["HIKING_ROUTES_E2E_DESTINATION"]
        else { throw XCTSkip("需要配置已确认的活动和独立的线路验收账号。") }

        let claims = try JWTExpParser.parseClaims(token)
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                     keychainService: "Hiking.PublicationAcceptance.\(UUID().uuidString)")
        await auth.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        let author = DestinationAPI(baseURL: endpoint, accountID: claims.accountID, tokens: auth)
        let visitor = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: auth)

        var input = HikingRoutePublicationInput()
        input.title = "武功山 iOS 发布验收"
        input.trimStartM = 0
        input.trimEndM = 0
        input.destinationId = destinationID
        let key = UUID()
        let preview: HikingRoutePublicationPreview
        var job: HikingPublicationJob
        let replay: HikingPublicationJob
        if let snapshot = env["HIKING_ROUTES_E2E_SNAPSHOT"].flatMap(UUID.init(uuidString:)) {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            preview = try decoder.decode(HikingRoutePublicationPreview.self,
                                         from: Data(XCTUnwrap(env["HIKING_ROUTES_E2E_PREVIEW"]).utf8))
            let backend = HikingOSSBackend(baseURL: endpoint, accountID: try XCTUnwrap(claims.accountID), tokens: auth)
            let receipt = try await backend.pendingSnapshot(activityID: activityID, snapshotID: snapshot)
            XCTAssertEqual(receipt.state, "pending")
            XCTAssertNotNil(receipt.track_file_id)
            var hashes: [UUID: String] = [:]
            for (id, hash) in try XCTUnwrap(receipt.photo_hashes) {
                hashes[try XCTUnwrap(UUID(uuidString: id))] = hash
            }
            let request = try HikingPendingPublicationRequest(
                activityID: activityID, snapshotID: snapshot, trackSHA256: XCTUnwrap(receipt.track_sha256),
                photoSHA256: hashes, input: input, previous: nil, scope: HikingPublicationScope(preview))
            job = try await author.createPublication(snapshot: request, key: key)
            XCTAssertEqual(job.state, "waiting_source")
            XCTAssertEqual(job.progress.uploaded, 6)
            XCTAssertEqual(job.progress.total, 8)
            XCTAssertEqual(job.previewId, snapshot)
            let live = try await author.activePublications(activity: activityID)
            XCTAssertEqual(live.items.first?.jobId, job.jobId)
            replay = try await author.createPublication(snapshot: request, key: key)
        } else {
            let activity = try await author.publicationActivity(activityID)
            preview = try await author.publicationPreview(input: input, destinationID: destinationID,
                                                          activity: activity, published: nil)
            XCTAssertEqual(Set(preview.waypoints.map(\.id)), Set(activity.waypoints.map(\.id)))
            XCTAssertEqual(Set(preview.photos.map(\.id)), Set(activity.attachments.map(\.id)))
            job = try await author.createPublication(previewID: preview.id, key: key)
            replay = try await author.createPublication(previewID: preview.id, key: key)
        }
        XCTAssertEqual(preview.geometry.lines.count, 2)
        XCTAssertGreaterThanOrEqual(preview.photos.count, 2)
        let lookup = try await author.publicationJob(id: nil, key: key)
        XCTAssertEqual(lookup.jobId, job.jobId)
        XCTAssertEqual(replay.jobId, job.jobId)
        for _ in 0..<30 where !job.finished {
            try await Task.sleep(for: .seconds(1))
            job = try await author.publicationJob(id: job.jobId, key: key)
        }
        XCTAssertEqual(job.state, "published")
        let route = try XCTUnwrap(job.result)
        let owned = try await author.ownedRoutes(activity: activityID.uuidString, route: route.id)
        let current = try XCTUnwrap(owned.items.first)
        XCTAssertEqual(current.sourceActivityId, activityID)
        XCTAssertEqual(current.trim, [0, 0])
        XCTAssertEqual(current.route.versionId, route.versionId)
        XCTAssertFalse(current.published.withdrawn)
        let publicVersion = try await visitor.routeVersion(route.versionId)
        XCTAssertEqual(publicVersion.id, route.id)
        XCTAssertEqual(publicVersion.publicAlbum.count, preview.photos.count)
        let photo = try XCTUnwrap(publicVersion.publicAlbum.first)
        let links = try await visitor.offlineFileLinks(versionID: route.versionId,
                                                       fileIDs: [photo.fileId, photo.thumbnailFileId])
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(publicVersion.geometry?.lines.count, 2)
        try await author.withdrawPublishedRoute(
            .init(routeID: route.id, versionID: route.versionId, versionNo: route.versionNo),
            key: UUID()
        )
        let after = try await author.ownedRoutes(activity: activityID.uuidString, route: route.id)
        XCTAssertTrue(try XCTUnwrap(after.items.first).published.withdrawn)
        do {
            _ = try await visitor.routeVersion(route.versionId)
            XCTFail("下架后游客不能继续读取版本详情。")
        } catch DestinationAPIError.http(404, _) {}
        await auth.clearTokens()
    }
}
