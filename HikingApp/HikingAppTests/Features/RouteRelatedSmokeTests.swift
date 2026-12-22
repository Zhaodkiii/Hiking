import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class RouteRelatedSmokeTests: XCTestCase {
    @MainActor func testPublishedRoutePlanningLayout() throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                     keychainService: "Hiking.RouteRelatedSmokeTests")
        let api = DestinationAPI(baseURL: base, accountID: 1, tokens: auth, cloudAllowed: { false })
        let route = HikingPublishedRoute(id: UUID().uuidString, versionId: UUID().uuidString, versionNo: 2,
                                         title: "测试线路", description: nil, difficulty: "moderate",
                                         distanceM: 11900, ascentM: nil, estimatedDurationS: nil, coverage: "complete",
                                         destinationId: UUID().uuidString, destinationName: "大蜀山", startDistanceM: nil,
                                         routeType: "loop", geometry: nil, demo: false, evidence: nil,
                                         photos: [.init(fileId: UUID(), thumbnailFileId: UUID())], assignmentOrigin: nil)
        let chat = ChatRuntime(api: api, store: try ChatStore(directory: nil))
        func contentHeight(_ planningAPI: DestinationAPI?, fromLiveMap: Bool = true) -> CGFloat {
            let section = PublishedRouteRelatedSection(api: api, route: route, selectRoute: nil, fromLiveMap: fromLiveMap)
                .environment(chat)
                .environment(\.hikingPlanningActions, HikingPlanningActions(api: planningAPI))
            let host = UIHostingController(rootView: section)
            return host.sizeThatFits(in: CGSize(width: 350, height: 1000)).height
        }
        let withPlanning = contentHeight(api)
        let withoutPlanning = contentHeight(nil)
        XCTAssertGreaterThan(withoutPlanning, 0)
        XCTAssertGreaterThanOrEqual(withPlanning - withoutPlanning, 150 + 2 * 44)
        XCTAssertGreaterThan(contentHeight(api, fromLiveMap: false), 0)
    }
}
