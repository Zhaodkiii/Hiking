import Foundation
import XCTest
@testable import HikingApp

/// Opt-in acceptance for a confirmed activity with a waypoint and two private OSS photos.
nonisolated final class HikingRoutePublicationEndToEndTests: XCTestCase {
    @MainActor func testPublishOnlySelectedActivityContentAndWithdraw() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["HIKING_ROUTES_E2E_URL"].flatMap(URL.init(string:)),
              let token = env["HIKING_ROUTES_E2E_AUTHOR_TOKEN"],
              let activityID = env["HIKING_ROUTES_E2E_ACTIVITY"].flatMap(UUID.init(uuidString:)),
              let destinationID = env["HIKING_ROUTES_E2E_DESTINATION"],
              let waypointID = env["HIKING_ROUTES_E2E_WAYPOINT"].flatMap(UUID.init(uuidString:)),
              let photoID = env["HIKING_ROUTES_E2E_PHOTO"].flatMap(UUID.init(uuidString:))
        else { throw XCTSkip("需要配置已确认的活动和独立的线路验收账号。") }

        let claims = try JWTExpParser.parseClaims(token)
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                     keychainService: "Hiking.PublicationAcceptance.\(UUID().uuidString)")
        await auth.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        let author = DestinationAPI(baseURL: endpoint, accountID: claims.accountID, tokens: auth)
        let visitor = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: auth)
        let activity = try await author.publicationActivity(activityID)

        var input = HikingRoutePublicationInput()
        input.title = "武功山 iOS 发布验收"
        input.trimStartM = 22
        input.trimEndM = 22
        input.waypointIDs = [waypointID]
        input.attachmentIDs = [photoID]
        let preview = try await author.publicationPreview(input: input, destinationID: destinationID,
                                                          activity: activity, published: nil)
        XCTAssertEqual(preview.geometry.lines.count, 2)
        XCTAssertEqual(preview.waypoints.map(\.id), [waypointID])
        XCTAssertEqual(preview.photos.map(\.id), [photoID])

        let submission = HikingRoutePublicationDraft.Submission(previewID: preview.id, key: UUID())
        let route = try await author.publishRoute(submission)
        let replay = try await author.publishRoute(submission)
        XCTAssertEqual(route.versionId, replay.versionId)
        let owned = try await author.ownedRoutes(activity: activityID.uuidString, route: route.id)
        let current = try XCTUnwrap(owned.items.first)
        XCTAssertEqual(current.sourceActivityId, activityID)
        XCTAssertEqual(current.trim, [22, 22])
        XCTAssertEqual(current.route.versionId, route.versionId)
        XCTAssertFalse(current.published.withdrawn)
        let publicVersion = try await visitor.routeVersion(route.versionId)
        XCTAssertEqual(publicVersion.id, route.id)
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
