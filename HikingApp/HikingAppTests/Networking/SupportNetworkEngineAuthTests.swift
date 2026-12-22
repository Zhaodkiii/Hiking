import XCTest
@testable import HikingApp

nonisolated final class SupportNetworkEngineAuthTests: XCTestCase {
    nonisolated private final class LogProbe: Logger, @unchecked Sendable {
        private let lock = NSLock()
        private var lines = [String]()
        var output: [String] { lock.withLock { lines } }
        func info(_ message: String, module: LogModule) { lock.withLock { lines.append(message) } }
        func debug(_ message: String, module: LogModule) { info(message, module: module) }
        func verbose(_ message: String, module: LogModule) { info(message, module: module) }
        func warning(_ message: String, module: LogModule) { info(message, module: module) }
        func error(_ message: String, module: LogModule) { info(message, module: module) }
    }

    @MainActor func testT072SuppressesUnknownPathsHeadersQueriesAndBodies() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); URLProtocolStub.reset() }
        let log = LogProbe()
        let transport = URLSessionNetworkTransport(session: session, logger: log)
        URLProtocolStub.requestHandler = { _ in
            StubHTTPResponse(statusCode: 403, headers: ["ETag": "marker-response"],
                             body: Data("marker-content".utf8))
        }
        for path in ["search", "nearby", "map-chat", "custom-cdn"] {
            var request = URLRequest(url: URL(string: "https://example.invalid/\(path)/marker-image?q=marker-place&lat=32.123456&Signature=marker-sign")!)
            request.httpMethod = "POST"
            request.httpBody = Data("marker-body".utf8)
            request.setValue("marker-id", forHTTPHeaderField: "X-Request-ID")
            request.setValue("marker-condition", forHTTPHeaderField: "If-None-Match")
            let result = try await transport.send(request)
            XCTAssertEqual(result.data, Data("marker-content".utf8))
        }
        let lines = log.output
        XCTAssertEqual(lines.count, 8)
        XCTAssertEqual(lines.filter { $0.contains("status=403") }.count, 4)
        XCTAssertFalse(lines.contains { $0.contains("marker") || $0.contains("32.123456") || $0.contains("?") })
    }

    nonisolated private struct StubHTTPResponse {
        var statusCode: Int
        var headers: [String: String]
        var body: Data
    }

    nonisolated private final class URLProtocolStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var requestHandler: ((URLRequest) -> StubHTTPResponse)?
        private static let requestCountLock = NSLock()
        nonisolated(unsafe) static var requestCount: Int = 0
        nonisolated(unsafe) static var refreshCount: Int = 0

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.requestCountLock.lock()
            Self.requestCount += 1
            if request.url?.path.contains("/auth/token/refresh") == true {
                Self.refreshCount += 1
            }
            Self.requestCountLock.unlock()

            guard let handler = Self.requestHandler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }

            let stub = handler(request)
            let url = request.url ?? URL(string: "http://localhost")!
            let httpResponse = HTTPURLResponse(
                url: url,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!

            client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func reset() {
            requestHandler = nil
            requestCountLock.lock()
            requestCount = 0
            refreshCount = 0
            requestCountLock.unlock()
        }
    }

    private func makeFakeJWT(expDate: Date, sub: String = "user") -> String {
        func base64URLEncode(_ data: Data) -> String {
            var str = data.base64EncodedString()
            str = str.replacingOccurrences(of: "+", with: "-")
            str = str.replacingOccurrences(of: "/", with: "_")
            str = str.replacingOccurrences(of: "=", with: "")
            return str
        }

        let header: [String: String] = ["alg": "none", "typ": "JWT"]
        let payload: [String: Any] = [
            "exp": Int(expDate.timeIntervalSince1970),
            "sub": sub
        ]
        let headerData = try! JSONSerialization.data(withJSONObject: header, options: [])
        let payloadData = try! JSONSerialization.data(withJSONObject: payload, options: [])
        return "\(base64URLEncode(headerData)).\(base64URLEncode(payloadData)).sig"
    }

    @MainActor
    private func makeEngine() -> SupportNetworkEngine {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        let session = URLSession(configuration: config)
        let transport = URLSessionNetworkTransport(session: session, logger: ConsoleLogger())
        let baseURL = URL(string: "http://localhost")!
        let provider = AuthTokenProvider(
            transport: transport, baseURL: baseURL,
            keychainService: "Hiking.Tests.Auth.\(UUID().uuidString)"
        )
        addTeardownBlock { await provider.clearTokens() }
        return SupportNetworkEngine(baseURL: baseURL, transport: transport, authProvider: provider)
    }

    override func tearDown() {
        URLProtocolStub.reset()
        super.tearDown()
    }

    @MainActor
    func testRefresh401PostsAuthInvalidationNotification() async throws {
        URLProtocolStub.reset()
        let accessJWT = makeFakeJWT(expDate: Date().addingTimeInterval(3600))
        let refreshJWT = makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh")

        URLProtocolStub.requestHandler = { req in
            let path = req.url?.path ?? ""
            if path.contains("/auth/token/refresh") {
                let body = Data(#"{"code":40102,"msg":"token_not_valid","data":{"request_id":"test"}}"#.utf8)
                return StubHTTPResponse(statusCode: 401, headers: ["Content-Type": "application/json"], body: body)
            }
            let body = Data(#"{"code":40102,"msg":"token_not_valid","data":{"request_id":"test"}}"#.utf8)
            return StubHTTPResponse(statusCode: 401, headers: ["Content-Type": "application/json"], body: body)
        }

        let engine = makeEngine()
        await engine.tokenStore().setTokens(
            AuthTokens(
                accessToken: accessJWT,
                refreshToken: refreshJWT,
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            )
        )

        let invalidation = expectation(forNotification: SupportAuthSessionInvalidation.notificationName, object: nil) { notification in
            (notification.userInfo?["source"] as? String)?.contains("refresh") == true
                || notification.userInfo?["message"] as? String == "token_not_valid"
        }

        do {
            let _: EmptyResponse = try await engine.send(
                .init(method: .get, path: "/api/v1/test/protected/", strategy: .init(requiresAuth: true))
            )
            XCTFail("Expected refresh failure")
        } catch SupportNetworkError.refreshFailed {
            // Expected.
        } catch {
            XCTFail("Expected SupportNetworkError.refreshFailed, got \(error)")
        }

        await fulfillment(of: [invalidation], timeout: 2.0)
        let authorization = try? await engine.tokenStore().authorizationHeaderValue()
        XCTAssertNil(authorization)
    }

    @MainActor
    func testConcurrent401TriggersSingleRefresh() async throws {
        URLProtocolStub.reset()
        let accessJWT = makeFakeJWT(expDate: Date().addingTimeInterval(3600))
        let refreshJWT = makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh")
        URLProtocolStub.requestHandler = { req in
            let path = req.url?.path ?? ""
            if path.contains("/auth/token/refresh") {
                // Temporary failure: keep tokens.
                return StubHTTPResponse(statusCode: 500, headers: [:], body: Data("oops".utf8))
            }
            let body = Data(#"{"code":40102,"msg":"token_not_valid","data":{}}"#.utf8)
            return StubHTTPResponse(statusCode: 401, headers: ["Content-Type": "application/json"], body: body)
        }

        let engine = makeEngine()
        await engine.tokenStore().setTokens(
            AuthTokens(
                accessToken: accessJWT,
                refreshToken: refreshJWT,
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            )
        )

        async let first: Void = {
            do {
                let _: EmptyResponse = try await engine.send(
                    .init(method: .get, path: "/api/v1/test/a/", strategy: .init(requiresAuth: true))
                )
            } catch {
                // expected
            }
        }()
        async let second: Void = {
            do {
                let _: EmptyResponse = try await engine.send(
                    .init(method: .get, path: "/api/v1/test/b/", strategy: .init(requiresAuth: true))
                )
            } catch {
                // expected
            }
        }()
        _ = await (first, second)

        XCTAssertEqual(URLProtocolStub.refreshCount, 1)
        let authorization = try? await engine.tokenStore().authorizationHeaderValue()
        XCTAssertEqual(authorization, "Bearer \(accessJWT)")
    }

    @MainActor
    func testRefreshTemporaryFailureDoesNotClearTokens() async throws {
        URLProtocolStub.reset()
        let accessJWT = makeFakeJWT(expDate: Date().addingTimeInterval(3600))
        let refreshJWT = makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh")

        URLProtocolStub.requestHandler = { req in
            let path = req.url?.path ?? ""
            if path.contains("/auth/token/refresh") {
                return StubHTTPResponse(statusCode: 500, headers: [:], body: Data("<html>bad gateway</html>".utf8))
            }
            let body = Data(#"{"code":40102,"msg":"token_not_valid","data":{}}"#.utf8)
            return StubHTTPResponse(statusCode: 401, headers: ["Content-Type": "application/json"], body: body)
        }

        let engine = makeEngine()
        await engine.tokenStore().setTokens(
            AuthTokens(
                accessToken: accessJWT,
                refreshToken: refreshJWT,
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            )
        )

        do {
            let _: EmptyResponse = try await engine.send(
                .init(method: .get, path: "/api/v1/test/protected/", strategy: .init(requiresAuth: true))
            )
            XCTFail("Expected temporary refresh failure")
        } catch SupportNetworkError.refreshFailed(_, let cause) {
            guard case .refreshTemporarilyUnavailable? = cause as? AuthTokenProviderError else {
                XCTFail("Expected a temporary provider error, got \(String(describing: cause))")
                return
            }
        } catch {
            XCTFail("Expected refreshTemporarilyUnavailable, got \(error)")
        }

        let authorization = try? await engine.tokenStore().authorizationHeaderValue()
        XCTAssertEqual(authorization, "Bearer \(accessJWT)")
    }
}

nonisolated final class DeviceRegistrationBootstrapGateTests: XCTestCase {
    @MainActor
    func testAuthInvalidatedOutcomeStopsBootstrap() {
        let outcome = DeviceRegistrationRequestOutcome.authSessionInvalidated
        XCTAssertFalse(outcome.allowsAccountBootstrap)
    }

    @MainActor
    func testRetryableFailureStopsBootstrapWithoutLogoutSemantics() {
        let outcome = DeviceRegistrationRequestOutcome.failedRetryable
        XCTAssertFalse(outcome.allowsAccountBootstrap)
    }

    @MainActor
    func testSubmittedAllowsBootstrap() {
        XCTAssertTrue(DeviceRegistrationRequestOutcome.submitted.allowsAccountBootstrap)
        XCTAssertTrue(DeviceRegistrationRequestOutcome.skippedSameLaunchSubmission.allowsAccountBootstrap)
    }
}

/// 故意忽略任务取消，模拟 logout/换号后旧请求仍返回响应。
@MainActor private final class SuspendedAuthTransport: SupportNetworkTransport {
    private var pending: CheckedContinuation<SupportTransportResponse, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func send(_ urlRequest: URLRequest) async throws -> SupportTransportResponse {
        await withCheckedContinuation {
            pending = $0
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        if pending == nil {
            await withCheckedContinuation { started = $0 }
        }
    }

    func respond(_ response: SupportTransportResponse) {
        pending?.resume(returning: response)
        pending = nil
    }
}

extension SupportNetworkEngineAuthTests {
    @MainActor
    func testLateRefreshCannotReplaceOrInvalidateNextLogin() async throws {
        let base = URL(string: "https://example.invalid")!
        let transport = SuspendedAuthTransport()
        let provider = AuthTokenProvider(transport: transport, baseURL: base,
            keychainService: "Hiking.Tests.LateRefresh.\(UUID().uuidString)")
        addTeardownBlock { await provider.clearTokens() }
        let expiry = Date().addingTimeInterval(3600)
        let old = makeFakeJWT(expDate: expiry, sub: "old")
        let new = makeFakeJWT(expDate: expiry, sub: "new")
        for status in [401, 200] {
            await provider.setTokens(.init(accessToken: old, refreshToken: old, expiresAt: expiry, tokenType: "Bearer"))
            let initial = await provider.sessionGeneration()
            let operation = Task { try await provider.forceRefreshTokens(for: initial) }
            await transport.waitUntilStarted()
            await provider.clearTokens()
            await provider.setTokens(.init(accessToken: new, refreshToken: new, expiresAt: expiry, tokenType: "Bearer"))
            let body = status == 401
                ? #"{"code":40105,"msg":"device_session_replaced"}"#
                : #"{"access":"\#(old)","refresh":"\#(old)"}"#
            transport.respond(.init(data: Data(body.utf8),
                httpResponse: HTTPURLResponse(url: base, statusCode: status, httpVersion: nil, headerFields: nil)!))
            do {
                _ = try await operation.value
                XCTFail("Old refresh should be cancelled")
            } catch is CancellationError {}
            let cleared = await provider.clearTokens(ifGeneration: initial)
            XCTAssertFalse(cleared)
            let header = try await provider.authorizationHeaderValue()
            XCTAssertEqual(header, "Bearer \(new)")
        }
    }

    @MainActor
    func testDeviceReplacedOnlyTerminatesAuthenticatedRequestAndDoesNotRefresh() async throws {
        URLProtocolStub.reset()
        URLProtocolStub.requestHandler = { _ in
            StubHTTPResponse(statusCode: 401, headers: [:],
                body: Data(#"{"code":-1,"msg":"device_session_replaced"}"#.utf8))
        }
        let engine = makeEngine()
        let provider = engine.tokenProvider()
        let expiry = Date().addingTimeInterval(3600)
        let token = makeFakeJWT(expDate: expiry)
        await provider.setTokens(.init(accessToken: token, refreshToken: token, expiresAt: expiry, tokenType: "Bearer"))
        let initial = await provider.sessionGeneration()
        _ = try? await engine.sendRaw(.init(method: .get, path: "/public/"))
        let afterPublic = await provider.sessionGeneration()
        XCTAssertEqual(initial, afterPublic)
        let invalidated = expectation(forNotification: SupportAuthSessionInvalidation.notificationName, object: nil) {
            $0.userInfo?["message"] as? String == "device_session_replaced" && $0.userInfo?["generation"] is UUID
        }
        _ = try? await engine.sendRaw(.init(method: .get, path: "/protected/", strategy: .init(requiresAuth: true)))
        await fulfillment(of: [invalidated], timeout: 2)
        XCTAssertEqual(URLProtocolStub.refreshCount, 0)
        let remaining = try? await provider.authorizationHeaderValue()
        XCTAssertNil(remaining)
    }
}

extension SupportNetworkEngineAuthTests {
    @MainActor
    func testQueuedLogoutAndLoginCannotTouchNewCredentials() async throws {
        URLProtocolStub.reset()
        let engine = makeEngine()
        let provider = engine.tokenProvider()
        let initial = await provider.sessionGeneration()
        let expiry = Date().addingTimeInterval(3600)
        let token = makeFakeJWT(expDate: expiry)
        let current = AuthTokens(accessToken: token, refreshToken: token, expiresAt: expiry, tokenType: "Bearer")
        await provider.setTokens(current)
        do {
            try await SupportBackend(engine: engine).auth.logout(generation: initial)
            XCTFail("An old logout must not send the current bearer token")
        } catch SupportNetworkError.cancelled {}
        do {
            try await provider.commitLogin(current, expected: initial)
            XCTFail("Late sign-in must not replace the active generation")
        } catch is CancellationError {}
        XCTAssertEqual(URLProtocolStub.requestCount, 0)
        let header = try await provider.authorizationHeaderValue()
        XCTAssertEqual(header, "Bearer \(token)")
    }
}
