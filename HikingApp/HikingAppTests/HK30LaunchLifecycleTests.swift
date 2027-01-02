import XCTest

@testable import HikingApp

/// Stand-in for auth, device registration and STS. No endpoint leaves the test host.
@MainActor private final class LaunchTransport: SupportNetworkTransport {
    enum Mode { case slow, gateway, rejected, deviceRejected }
    var mode: Mode
    var reachedSTS = false
    private(set) var sessionRequests = 0
    var holding = true

    init(_ mode: Mode) { self.mode = mode }
    func release() { holding = false }
    func send(_ request: URLRequest) async throws -> SupportTransportResponse {
        let url = try XCTUnwrap(request.url)
        var status = 200
        let body: String
        let rejection = #"{"code":40105,"msg":"device_session_replaced","data":{}}"#
        if url.path.contains("/auth/session") {
            sessionRequests += 1
            if mode == .gateway { throw SupportNetworkError.invalidResponse }
            if mode == .rejected {
                status = 401
                body = rejection
            } else {
                body = #"{"code":0,"msg":"ok","data":{"user_id":55,"display_name":"Verified","is_pro":false}}"#
            }
        } else if url.path.contains("/device/register") {
            if mode == .deviceRejected, request.value(forHTTPHeaderField: "Authorization") != nil {
                status = 401
                body = rejection
            } else {
                body = #"{"code":0,"msg":"ok","data":{"user_id":55,"registered":true}}"#
            }
        } else {
            reachedSTS = true
            let deadline = Date.now.addingTimeInterval(6)
            while holding && Date.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            throw SupportNetworkError.invalidResponse
        }
        return SupportTransportResponse(
            data: Data(body.utf8),
            httpResponse: try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}

nonisolated final class HK30LaunchLifecycleTests: XCTestCase {
    @MainActor private func launch(_ mode: LaunchTransport.Mode) async throws -> (
        AppLifecycleCoordinator, AppSessionStore, LaunchTransport, SessionSnapshotStore
    ) {
        let key = "HK30.lifecycle." + UUID().uuidString
        let snapshot = try XCTUnwrap(SessionSnapshotStore(suiteName: key))
        let transport = LaunchTransport(mode)
        let url = URL(string: "https://hk30-tests.invalid/")!
        let provider = AuthTokenProvider(transport: transport, baseURL: url, keychainService: key)
        let engine = SupportNetworkEngine(baseURL: url, transport: transport, authProvider: provider)
        let cache = DeviceCache(userDefaults: try XCTUnwrap(UserDefaults(suiteName: key)))
        let backend = SupportBackend(engine: engine, deviceCache: cache)
        let expiry = Date.now.addingTimeInterval(3600)
        let claims = Data(#"{"exp":\#(Int(expiry.timeIntervalSince1970)),"user_id":55,"sub":"user"}"#.utf8)
            .base64EncodedString().replacingOccurrences(of: "=", with: "")
        let token = "eyJhbGciOiJub25lIn0.\(claims).sig"
        try await snapshot.save(UserSession(accountID: 55, email: "", displayName: "Local", signedInAt: .now))
        await provider.setTokens(
            AuthTokens(accessToken: token, refreshToken: token, expiresAt: expiry, tokenType: "Bearer"))
        let store = AppSessionStore(
            snapshotStore: snapshot, tokenProvider: provider,
            restoreSessionUseCase: RestoreSessionUseCase(
                authRepository: DefaultAuthRepository(backend: backend, snapshotStore: snapshot)))
        let logger = ConsoleLogger()
        let lifecycle = AppLifecycleCoordinator(
            sessionStore: store,
            appBootstrapper: AppBootstrapper(logger: logger),
            deviceRegistration: DeviceRegistrationCoordinator(backend: backend, logger: logger),
            accountSessionRuntime: AccountSessionRuntime(
                routeCoordinator: RouteCoordinator(), storageRegistry: StorageRegistry(entries: []), logger: logger),
            logger: logger)
        addTeardownBlock {
            await lifecycle.suspendValidation()
            await transport.release()
            await provider.clearTokens()
            UserDefaults(suiteName: key)?.removePersistentDomain(forName: key)
        }
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: false, networkSatisfied: false)
        guard case .signedIn(let user) = lifecycle.sessionState else {
            XCTFail("Expected local identity before network validation")
            throw URLError(.unknown)
        }
        XCTAssertEqual(user.displayName, "Local")
        XCTAssertFalse(lifecycle.canUseCloud)
        return (lifecycle, store, transport, snapshot)
    }

    @MainActor private func online(_ lifecycle: AppLifecycleCoordinator, until ready: () async -> Bool) async throws {
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: true)
        let end = Date.now.addingTimeInterval(4)
        while Date.now < end {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTFail("Timed out waiting for authorization \(lifecycle.authorization)")
    }

    @MainActor func testLocalInboxIdentityDoesNotWaitForRemoteChecksOrSlowUploadCredentials() async throws {
        let (lifecycle, _, transport, _) = try await launch(.slow)
        try await online(lifecycle) { lifecycle.canUseCloud }
        XCTAssertFalse(transport.reachedSTS)
        XCTAssertTrue(lifecycle.canUseCloud)
        XCTAssertEqual(lifecycle.preparedAccountID, 55)
        transport.release()
    }

    @MainActor func testShortResumesReuseValidationButReconnectionChecksAgain() async throws {
        let (lifecycle, _, transport, _) = try await launch(.slow)
        try await online(lifecycle) { lifecycle.canUseCloud }
        XCTAssertEqual(transport.sessionRequests, 1)

        for _ in 0..<10 {
            lifecycle.suspendValidation()
            await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: true)
            XCTAssertTrue(lifecycle.canUseCloud)
        }
        // Let any erroneously queued validation run before checking the transport.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(transport.sessionRequests, 1)

        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: false)
        XCTAssertFalse(lifecycle.canUseCloud)
        try await online(lifecycle) { lifecycle.canUseCloud }
        XCTAssertEqual(transport.sessionRequests, 2)
    }

    @MainActor func testRefreshDeadlineSurvivesResumesAndHonorsTeamTransitions() {
        let start = Date(timeIntervalSince1970: 10000)
        var window = RefreshWindow(seconds: 300)
        XCTAssertEqual(window.remaining(at: start), 0)
        window.recordSuccess(at: start)
        let resume = start.addingTimeInterval(20)
        XCTAssertEqual(window.remaining(at: resume), 280)
        XCTAssertEqual(window.remaining(at: resume, until: start.addingTimeInterval(30)), 10)
        XCTAssertEqual(window.remaining(at: resume, until: start.addingTimeInterval(15)), 0)
        XCTAssertEqual(window.remaining(at: start.addingTimeInterval(300)), 0)
        XCTAssertEqual(window.remaining(at: start.addingTimeInterval(-1)), 0)
        window.invalidate()
        XCTAssertEqual(window.remaining(at: resume), 0)
    }

    @MainActor func testGatewayFailureRetainsLocalOwnerAndDoesNotAuthorizeCloud() async throws {
        let (lifecycle, _, _, snapshot) = try await launch(.gateway)
        try await online(lifecycle) { lifecycle.authorization == .retrying }
        guard case .signedIn(let user) = lifecycle.sessionState else { return XCTFail("Unexpected sign-out") }
        XCTAssertEqual(user.accountID, 55)
        XCTAssertFalse(lifecycle.canUseCloud)
        let saved = await snapshot.load()
        XCTAssertEqual(saved?.accountID, 55)
    }

    @MainActor func testNearbyRetryRevalidatesCloudAfterGatewayRecovery() async throws {
        let (lifecycle, _, transport, _) = try await launch(.gateway)
        try await online(lifecycle) { lifecycle.authorization == .retrying }
        XCTAssertFalse(lifecycle.canUseCloud)
        transport.mode = .slow
        await lifecycle.retryCloudValidation()
        XCTAssertTrue(lifecycle.canUseCloud)
        XCTAssertEqual(lifecycle.preparedAccountID, 55)
    }

    @MainActor func testSessionRefusalAndDeviceRefusalBothTerminateLocalSession() async throws {
        for mode in [LaunchTransport.Mode.rejected, .deviceRejected] {
            let (lifecycle, store, _, snapshot) = try await launch(mode)
            try await online(lifecycle) { lifecycle.authorization == .requiresLogin }
            XCTAssertEqual(store.state, .signedOut)
            XCTAssertFalse(lifecycle.canUseCloud)
            XCTAssertTrue(lifecycle.invalidationMessage?.contains((L10n.usesChinese ? "其他设备" : "another device")) == true)
            let saved = await snapshot.load()
            XCTAssertNil(saved)
            lifecycle.suspendValidation()
        }
    }

    @MainActor func testOldDeviceRefusalCannotEraseSameAccountRelogin() async throws {
        let (_, store, _, snapshot) = try await launch(.slow)
        let owner = await store.registrationOwner(for: 55)
        let replacement = UserSession(
            accountID: 55, email: "", displayName: "New", signedInAt: Date.now.addingTimeInterval(10))
        try await snapshot.save(replacement)
        store.setAuthenticated(replacement)
        let rejected = await store.rejectRegistration(try XCTUnwrap(owner))
        XCTAssertFalse(rejected)
        XCTAssertEqual(store.state, .signedIn(replacement))
        let saved = await snapshot.load()
        XCTAssertEqual(saved?.displayName, "New")
    }
}
