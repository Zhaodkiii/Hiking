import Foundation
import XCTest
@testable import HikingApp

/// Opt-in acceptance test for two published versions backed by a development OSS bucket.
nonisolated final class HikingOfflineRouteEndToEndTests: XCTestCase {
    nonisolated private final class DisconnectedTransfer: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }

    @MainActor func testOlderPackageStillOpensAfterAnInterruptedUpdateAndAppRestart() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["HIKING_ROUTES_E2E_URL"].flatMap(URL.init(string:)),
              let firstVersion = environment["HIKING_ROUTES_E2E_V1"],
              let secondVersion = environment["HIKING_ROUTES_E2E_V2"]
        else { throw XCTSkip("需要配置隔离的线路验收服务和两个版本。") }

        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                     keychainService: "Hiking.OfflineAcceptance.\(UUID().uuidString)")
        let api = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: auth)
        let first = try await api.routeVersion(firstVersion)
        let second = try await api.routeVersion(secondVersion)
        XCTAssertEqual(first.id, second.id)
        XCTAssertLessThan(first.versionNo, second.versionNo)

        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let onlineStore = HikingOfflineRouteStore(workspace: workspace)
        let firstPackage = try await onlineStore.prepare(first, api: api)
        try await onlineStore.download(firstPackage, api: api)
        let nextPackage = try await onlineStore.prepare(second, api: api)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DisconnectedTransfer.self]
        let reopened = HikingOfflineRouteStore(workspace: workspace, transfer: URLSession(configuration: config))
        do {
            try await reopened.download(nextPackage, api: api)
            XCTFail("断网时第二版不能标记为已下载。")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }

        let saved = try XCTUnwrap(reopened.downloaded(first, server: endpoint))
        let content = try await reopened.open(saved)
        XCTAssertEqual(content.route.versionId, first.versionId)
        XCTAssertEqual(content.route.geometry?.lines.count, 2)
        XCTAssertEqual(content.waypoints.count, 1)
        XCTAssertNil(reopened.downloaded(second, server: endpoint))

        try await onlineStore.download(nextPackage, api: api)
        let pinnedVersions = reopened.packages(server: endpoint).map(\.route.versionId)
        XCTAssertEqual(Set(pinnedVersions), Set([first.versionId, second.versionId]))
    }
}
