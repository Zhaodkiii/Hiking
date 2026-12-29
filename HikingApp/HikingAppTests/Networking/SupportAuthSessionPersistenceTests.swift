import XCTest
@testable import HikingApp

nonisolated final class SupportAuthSessionPersistenceTests: XCTestCase {
    nonisolated private struct StubHTTPResponse {
        var statusCode: Int
        var headers: [String: String] = [:]
        var body: Data
    }

    nonisolated private final class URLProtocolStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var requestHandler: ((URLRequest) -> StubHTTPResponse)?
        private static let requestCountLock = NSLock()
        nonisolated(unsafe) static var refreshCount: Int = 0
        nonisolated(unsafe) static var sessionCount: Int = 0

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.requestCountLock.lock()
            if request.url?.path.contains("/auth/token/refresh") == true {
                Self.refreshCount += 1
            }
            if request.url?.path.contains("/auth/session") == true {
                Self.sessionCount += 1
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
            refreshCount = 0
            sessionCount = 0
            requestCountLock.unlock()
        }
    }

    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "support.auth.session.tests.\(UUID().uuidString)"
        URLProtocolStub.reset()
    }

    override func tearDown() {
        URLProtocolStub.reset()
        if let suiteName {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        super.tearDown()
    }

    @MainActor
    func testRestoreSession_returnsNilWhenSnapshotExistsButKeychainMissing() async throws {
        let engine = makeEngine()
        let tokenProvider = engine.tokenStore()
        let snapshotStore = try makeSnapshotStore()
        try await snapshotStore.save(
            UserSession(accountID: 11, email: "a@b.com", displayName: "A", signedInAt: Date())
        )

        let repository = DefaultAuthRepository(
            backend: SupportBackend(engine: engine),
            snapshotStore: snapshotStore,
            logger: ConsoleLogger()
        )
        let restored = await repository.validateSession()
        guard case .rejected = restored else { return XCTFail("Expected rejection") }
        let loadedAfterRestore = await snapshotStore.load()
        let tokensAfterRestore = try? await tokenProvider.authorizationHeaderValue()
        XCTAssertNil(loadedAfterRestore)
        XCTAssertNil(tokensAfterRestore)
    }

    @MainActor
    func testRestoreSession_keepsCachedSessionOnTemporaryRefreshFailure() async throws {
        let expiresAt = Date().addingTimeInterval(10)
        let nearExpiryAccess = makeFakeJWT(expDate: expiresAt)
        let refresh = makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh")
        let engine = makeEngine()
        let tokenProvider = engine.tokenStore()
        await tokenProvider.setTokens(
            AuthTokens(accessToken: nearExpiryAccess, refreshToken: refresh, expiresAt: expiresAt, tokenType: "Bearer")
        )

        URLProtocolStub.requestHandler = { req in
            if req.url?.path.contains("/auth/token/refresh") == true {
                return StubHTTPResponse(
                    statusCode: 500,
                    body: Data(#"{"code":500,"msg":"temporary"}"#.utf8)
                )
            }
            return StubHTTPResponse(statusCode: 500, body: Data())
        }

        let snapshotStore = try makeSnapshotStore()
        let cached = UserSession(
            accountID: 99,
            email: "c@d.com",
            displayName: "Cached",
            signedInAt: Date(timeIntervalSince1970: 1_700_000_000),
            signInMethod: .apple,
            isPro: true
        )
        try await snapshotStore.save(cached)

        let repository = DefaultAuthRepository(
            backend: SupportBackend(engine: engine),
            snapshotStore: snapshotStore,
            logger: ConsoleLogger()
        )
        let restored = await repository.validateSession()
        XCTAssertEqual(restored, .retry)
        let retained = await snapshotStore.load()
        XCTAssertEqual(retained, cached)
        let tokensAfterRestore = try? await tokenProvider.authorizationHeaderValue()
        let loadedAfterRestore = await snapshotStore.load()
        XCTAssertNotNil(tokensAfterRestore)
        XCTAssertEqual(loadedAfterRestore?.accountID, 99)
        XCTAssertGreaterThan(URLProtocolStub.refreshCount, 0)
    }

    @MainActor
    func testRestoreSession_clearsStateOnDefinitiveRefreshFailure() async throws {
        let expiresAt = Date().addingTimeInterval(10)
        let nearExpiryAccess = makeFakeJWT(expDate: expiresAt)
        let refresh = makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh")
        let engine = makeEngine()
        let tokenProvider = engine.tokenStore()
        await tokenProvider.setTokens(
            AuthTokens(accessToken: nearExpiryAccess, refreshToken: refresh, expiresAt: expiresAt, tokenType: "Bearer")
        )

        let repositoryInvalidation = expectation(
            forNotification: SupportAuthSessionInvalidation.notificationName,
            object: nil
        ) { notification in
            notification.userInfo?["source"] as? String == "AuthTokenProvider.performRefresh"
        }

        URLProtocolStub.requestHandler = { req in
            if req.url?.path.contains("/auth/token/refresh") == true {
                return StubHTTPResponse(
                    statusCode: 401,
                    body: Data(#"{"code":401,"msg":"token_not_valid"}"#.utf8)
                )
            }
            return StubHTTPResponse(statusCode: 500, body: Data())
        }

        let snapshotStore = try makeSnapshotStore()
        try await snapshotStore.save(
            UserSession(accountID: 55, email: "", displayName: "X", signedInAt: Date(), signInMethod: .phone)
        )

        let repository = DefaultAuthRepository(
            backend: SupportBackend(engine: engine),
            snapshotStore: snapshotStore,
            logger: ConsoleLogger()
        )
        let restored = await repository.validateSession()
        guard case .rejected = restored else { return XCTFail("Expected rejection") }
        let loadedAfterRestore = await snapshotStore.load()
        let tokensAfterRestore = try? await tokenProvider.authorizationHeaderValue()
        XCTAssertNil(loadedAfterRestore)
        XCTAssertNil(tokensAfterRestore)
        await fulfillment(of: [repositoryInvalidation], timeout: 2)
    }

    @MainActor
    func testRestoreSession_fetchesCurrentSessionAndMergesWhenTokenValid() async throws {
        let expiresAt = Date().addingTimeInterval(3600)
        let access = makeFakeJWT(expDate: expiresAt)
        let refresh = makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh")
        let engine = makeEngine()
        let tokenProvider = engine.tokenStore()
        await tokenProvider.setTokens(
            AuthTokens(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, tokenType: "Bearer")
        )

        URLProtocolStub.requestHandler = { req in
            if req.url?.path.contains("/auth/session") == true {
                let body = Data("""
                {"code":0,"msg":"ok","data":{"user_id":88,"email":"new@e.com","display_name":"Remote","is_pro":true,"sign_in_method":"apple"}}
                """.utf8)
                return StubHTTPResponse(statusCode: 200, body: body)
            }
            return StubHTTPResponse(statusCode: 500, body: Data())
        }

        let snapshotStore = try makeSnapshotStore()
        let cached = UserSession(
            accountID: 88,
            email: "old@e.com",
            displayName: "Local",
            signedInAt: Date(timeIntervalSince1970: 1_700_000_000),
            signInMethod: .apple,
            isPro: false
        )
        try await snapshotStore.save(cached)

        let repository = DefaultAuthRepository(
            backend: SupportBackend(engine: engine),
            snapshotStore: snapshotStore,
            logger: ConsoleLogger()
        )
        let maybeRestored = await repository.validateSession()
        guard case .verified(let restored) = maybeRestored else { return XCTFail("Expected verification") }
        XCTAssertEqual(restored.accountID, 88)
        XCTAssertEqual(restored.isPro, true)
        XCTAssertEqual(restored.displayName, "Remote")
        XCTAssertEqual(restored.email, "new@e.com")
        XCTAssertEqual(restored.signedInAt, cached.signedInAt)
        XCTAssertEqual(URLProtocolStub.sessionCount, 1)
    }

    @MainActor
    func testLoginResult_buildsTokensAndProfileWithoutEmbeddingTokensInSession() throws {
        let json = """
        {
          "user_id": 12,
          "access_token": "\(makeFakeJWT(expDate: Date().addingTimeInterval(3600)))",
          "refresh_token": "refresh-token",
          "expires_in": 7200,
          "token_type": "Bearer"
        }
        """.data(using: .utf8)!

        let result = try JSONDecoder.supportDefault.decode(SupportAuthAPI.LoginResult.self, from: json)
        let tokens = AuthTokens(
            accessToken: result.accessToken,
            refreshToken: result.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(result.expiresIn)),
            tokenType: result.tokenType
        )
        XCTAssertEqual(tokens.refreshToken, "refresh-token")
        XCTAssertEqual(tokens.tokenType, "Bearer")
        XCTAssertGreaterThan(tokens.expiresAt.timeIntervalSinceNow, 7000)

        let session = UserSession(
            accountID: result.userId,
            email: "u@e.com",
            displayName: "User",
            signedInAt: Date(),
            signInMethod: .email,
            isPro: false,
            isNewUser: false
        )
        let encoded = try JSONEncoder.supportDefault.encode(session)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["access_token"])
        XCTAssertNil(object["refresh_token"])
        XCTAssertEqual(object["account_id"] as? Int, 12)
        XCTAssertEqual(session.userID, 12)
        XCTAssertNil(object["user_id"])
    }

    @MainActor
    func testSnapshotSave_neverPersistsTokenFields() async throws {
        let snapshotStore = try makeSnapshotStore()
        try await snapshotStore.save(
            UserSession(
                accountID: 1,
                email: "e@e.com",
                displayName: "N",
                signedInAt: Date(),
                signInMethod: .apple,
                isPro: false
            )
        )
        let data = try XCTUnwrap(UserDefaults(suiteName: suiteName)?.data(forKey: "support.session.snapshot.v1"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["access_token"])
        XCTAssertNil(object["refresh_token"])
        XCTAssertNil(object["token_type"])
        XCTAssertEqual(object["account_id"] as? Int, 1)
    }

    @MainActor
    func testLogout_clearsLocalStateAndSetsSignedOutEvenWhenServerLogoutFails() async throws {
        let engine = makeEngine()
        let tokenProvider = engine.tokenStore()
        await tokenProvider.setTokens(
            AuthTokens(
                accessToken: makeFakeJWT(expDate: Date().addingTimeInterval(3600)),
                refreshToken: makeFakeJWT(expDate: Date().addingTimeInterval(86400), sub: "refresh"),
                expiresAt: Date().addingTimeInterval(3600),
                tokenType: "Bearer"
            )
        )

        URLProtocolStub.requestHandler = { _ in
            StubHTTPResponse(statusCode: 500, body: Data(#"{"code":500,"msg":"logout failed"}"#.utf8))
        }

        let snapshotStore = try makeSnapshotStore()
        let session = UserSession(
            accountID: 77,
            email: "l@e.com",
            displayName: "Logout",
            signedInAt: Date(),
            signInMethod: .apple,
            isPro: false
        )
        try await snapshotStore.save(session)

        let sessionStore = AppSessionStore(snapshotStore: snapshotStore, tokenProvider: tokenProvider)
        sessionStore.setAuthenticated(session)
        XCTAssertEqual(sessionStore.state, .signedIn(session))

        let repository = DefaultAuthRepository(
            backend: SupportBackend(engine: engine),
            snapshotStore: snapshotStore,
            logger: ConsoleLogger()
        )
        sessionStore.beginSignOut()
        XCTAssertTrue(sessionStore.isSigningOut)
        let ignored = await sessionStore.invalidate(generation: tokenProvider.sessionGeneration())
        XCTAssertFalse(ignored)
        try await SignOutUseCase(authRepository: repository).execute()
        sessionStore.setSignedOut()

        XCTAssertEqual(sessionStore.state, .signedOut)
        XCTAssertFalse(sessionStore.isSigningOut)
        let loaded = await snapshotStore.load()
        let tokens = try? await tokenProvider.authorizationHeaderValue()
        XCTAssertNil(loaded)
        XCTAssertNil(tokens)
    }

    // MARK: - Helpers

    @MainActor
    func testOfflineRestoresOnlyMatchingIdentityWithoutNetwork() async throws {
        let provider = makeEngine().tokenStore()
        let snapshot = try makeSnapshotStore()
        let current = Date()
        let expired = current.addingTimeInterval(-3_600)
        let currentRefresh = current.addingTimeInterval(3_600)
        try await snapshot.save(UserSession(accountID: 55, email: "", displayName: "", signedInAt: current))
        let store = AppSessionStore(snapshotStore: snapshot, tokenProvider: provider)

        await provider.setTokens(AuthTokens(
            accessToken: makeFakeJWT(expDate: expired, accountID: 55),
            refreshToken: makeFakeJWT(expDate: currentRefresh, sub: "refresh", accountID: 56),
            expiresAt: expired, tokenType: "Bearer"
        ))
        await store.restoreIfNeeded()
        XCTAssertEqual(store.state, .signedOut)

        await provider.setTokens(AuthTokens(
            accessToken: makeFakeJWT(expDate: expired, accountID: 55),
            refreshToken: makeFakeJWT(expDate: currentRefresh, sub: "refresh", accountID: 55),
            expiresAt: expired, tokenType: "Bearer"
        ))
        let nextLaunch = AppSessionStore(snapshotStore: snapshot, tokenProvider: provider)
        await nextLaunch.restoreIfNeeded()
        let local = await snapshot.load()
        XCTAssertEqual(nextLaunch.state, .signedIn(try XCTUnwrap(local)))
        XCTAssertEqual(URLProtocolStub.refreshCount, 0)
        XCTAssertEqual(URLProtocolStub.sessionCount, 0)
    }

    @MainActor
    func testExpiredCredentialsIdentifyLocalOwnerAndStaleInvalidationCannotSignOutNewLogin() async throws {
        let provider = makeEngine().tokenStore()
        let snapshot = try makeSnapshotStore()
        let expired = Date().addingTimeInterval(-3600)
        let session = UserSession(accountID: 55, email: "", displayName: "Local", signedInAt: expired)
        try await snapshot.save(session)
        let oldGeneration = await provider.sessionGeneration()
        await provider.setTokens(AuthTokens(
            accessToken: makeFakeJWT(expDate: expired, accountID: 55),
            refreshToken: makeFakeJWT(expDate: expired, sub: "refresh", accountID: 55),
            expiresAt: expired, tokenType: "Bearer"
        ))
        let store = AppSessionStore(snapshotStore: snapshot, tokenProvider: provider)
        await store.restoreIfNeeded()
        let ignored = await store.invalidate(generation: oldGeneration)
        XCTAssertFalse(ignored)
        guard case .signedIn(let local) = store.state else { return XCTFail("Lost local user") }
        XCTAssertEqual(local.accountID, 55)
        XCTAssertEqual(URLProtocolStub.refreshCount, 0)
        XCTAssertEqual(URLProtocolStub.sessionCount, 0)
        let revoked = await store.invalidate(generation: provider.sessionGeneration())
        XCTAssertTrue(revoked)
        XCTAssertEqual(store.state, .signedOut)
        let cleared = await snapshot.load()
        XCTAssertNil(cleared)
    }

    @MainActor
    func testReconnectionVerifiesLocalAccountAndOfflineLogoutDoesNotContactServer() async throws {
        let logger = ConsoleLogger()
        let engine = makeEngine()
        let provider = engine.tokenStore()
        let snapshot = try makeSnapshotStore()
        let expiry = Date().addingTimeInterval(3600)
        try await snapshot.save(UserSession(accountID: 55, email: "", displayName: "Local", signedInAt: .now))
        await provider.setTokens(AuthTokens(
            accessToken: makeFakeJWT(expDate: expiry, accountID: 55),
            refreshToken: makeFakeJWT(expDate: expiry, sub: "refresh", accountID: 55),
            expiresAt: expiry, tokenType: "Bearer"
        ))
        let backend = SupportBackend(engine: engine, deviceCache: DeviceCache(
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suiteName))
        ))
        let store = AppSessionStore(snapshotStore: snapshot, tokenProvider: provider)
        let lifecycle = AppLifecycleCoordinator(
            sessionStore: store,
            appBootstrapper: AppBootstrapper(logger: logger),
            deviceRegistration: DeviceRegistrationCoordinator(backend: backend, logger: logger),
            accountSessionRuntime: AccountSessionRuntime(
                routeCoordinator: RouteCoordinator(), storageRegistry: StorageRegistry(entries: []), logger: logger
            ),
            logger: logger
        )
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: false, networkSatisfied: false)
        guard case .signedIn(let profile) = lifecycle.sessionState else { return XCTFail("Expected local identity") }
        XCTAssertEqual(profile.displayName, "Local")
        XCTAssertFalse(lifecycle.canUseCloud)
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: false)
        XCTAssertEqual(lifecycle.sessionState, .signedIn(profile))
        XCTAssertEqual(URLProtocolStub.sessionCount, 0)
        let repository = DefaultAuthRepository(backend: backend, snapshotStore: snapshot)
        store.bindRestoreSessionUseCase(RestoreSessionUseCase(authRepository: repository))
        URLProtocolStub.requestHandler = { request in
            if request.url?.path.contains("/auth/session") == true {
                return StubHTTPResponse(statusCode: 200, body: Data(
                    #"{"code":0,"msg":"ok","data":{"user_id":55,"display_name":"Verified","is_pro":false}}"#.utf8))
            }
            if request.url?.path.contains("/device/register") == true {
                return StubHTTPResponse(statusCode: 200, body: Data(
                    #"{"code":0,"msg":"ok","data":{"user_id":55,"registered":true}}"#.utf8))
            }
            return StubHTTPResponse(statusCode: 503, body: Data())
        }
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: true)
        for _ in 0..<200 where !lifecycle.canUseCloud { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(lifecycle.canUseCloud)
        XCTAssertEqual(URLProtocolStub.sessionCount, 1)
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: false)
        XCTAssertFalse(lifecycle.canUseCloud)
        guard case let .signedIn(local) = lifecycle.sessionState else { return XCTFail("Lost identity") }
        XCTAssertEqual(local.displayName, "Verified")
        URLProtocolStub.requestHandler = { _ in
            XCTFail("Unexpected request during local logout")
            return StubHTTPResponse(statusCode: 503, body: Data())
        }
        store.beginSignOut()
        try await SignOutUseCase(authRepository: repository).execute(notifyServer: false)
        store.setSignedOut()
        let relaunched = AppSessionStore(snapshotStore: snapshot, tokenProvider: provider)
        await relaunched.restoreIfNeeded()
        XCTAssertEqual(relaunched.state, .signedOut)
        let hasCredentials = await provider.hasMatchingIdentity(for: 55)
        XCTAssertFalse(hasCredentials)
    }

    @MainActor
    func testOfflineLifecycleShowsLocalIdentityButNotCloudAndHandlesReplacementOnlyOnce() async throws {
        let logger = ConsoleLogger()
        let engine = makeEngine()
        let provider = engine.tokenStore()
        let snapshot = try makeSnapshotStore()
        let expiry = Date().addingTimeInterval(3600)
        try await snapshot.save(UserSession(accountID: 55, email: "", displayName: "Local", signedInAt: .now))
        await provider.setTokens(AuthTokens(
            accessToken: makeFakeJWT(expDate: expiry, accountID: 55),
            refreshToken: makeFakeJWT(expDate: expiry, sub: "refresh", accountID: 55),
            expiresAt: expiry, tokenType: "Bearer"
        ))
        let backend = SupportBackend(engine: engine, deviceCache: DeviceCache(
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suiteName))
        ))
        let store = AppSessionStore(snapshotStore: snapshot, tokenProvider: provider)
        let lifecycle = AppLifecycleCoordinator(
            sessionStore: store,
            appBootstrapper: AppBootstrapper(logger: logger),
            deviceRegistration: DeviceRegistrationCoordinator(backend: backend, logger: logger),
            accountSessionRuntime: AccountSessionRuntime(
                routeCoordinator: RouteCoordinator(), storageRegistry: StorageRegistry(entries: []), logger: logger
            ),
            logger: logger
        )
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: false, networkSatisfied: false)
        guard case .signedIn(let profile) = lifecycle.sessionState else { return XCTFail("Expected local identity") }
        XCTAssertEqual(profile.displayName, "Local")
        XCTAssertFalse(lifecycle.canUseCloud)
        await lifecycle.bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: true, networkSatisfied: false)
        XCTAssertEqual(lifecycle.sessionState, .signedIn(profile))
        XCTAssertEqual(URLProtocolStub.sessionCount, 0)
        let generation = await provider.sessionGeneration()
        await lifecycle.handleServerAuthInvalidationIfNeeded(generation: generation, code: 40105, message: "")
        XCTAssertEqual(lifecycle.sessionState, .signedOut)
        XCTAssertEqual(lifecycle.authorization, .requiresLogin)
        XCTAssertTrue(lifecycle.invalidationMessage?.contains((L10n.usesChinese ? "其他设备" : "another device")) == true)
        lifecycle.dismissInvalidationMessage()
        await lifecycle.handleServerAuthInvalidationIfNeeded(generation: generation, code: 40105, message: "")
        XCTAssertNil(lifecycle.invalidationMessage)
    }

    @MainActor
    func testDelayedProfileCannotRestoreLoggedOutOrReplacedSnapshot() async throws {
        let store = try makeSnapshotStore()
        let previous = UserSession(accountID: 55, email: "", displayName: "Old", signedInAt: Date())
        try await store.save(previous)
        let revision = await store.revision
        await store.clear()
        let afterLogout = try await store.replace(previous, ifRevision: revision)
        XCTAssertFalse(afterLogout)
        try await store.save(UserSession(accountID: 77, email: "", displayName: "New", signedInAt: Date()))
        let afterLogin = try await store.replace(previous, ifRevision: revision)
        XCTAssertFalse(afterLogin)
        let loaded = await store.load()
        XCTAssertEqual(loaded?.accountID, 77)
    }

    @MainActor
    func testInvalidationMessagesAreSpecificAndDoNotDisplayRawBackendText() {
        XCTAssertTrue(AppLifecycleCoordinator.reauthenticationMessage(code: 40105, message: "").contains((L10n.usesChinese ? "其他设备" : "another device")))
        XCTAssertTrue(AppLifecycleCoordinator.reauthenticationMessage(code: 40103, message: "").contains((L10n.usesChinese ? "不可用" : "unavailable")))
        XCTAssertFalse(AppLifecycleCoordinator.reauthenticationMessage(code: nil, message: "raw").contains("raw"))
    }

    @MainActor
    func testInternationalLoginPersistsSession() async throws {
        for method in [UserSession.SignInMethod.email, .google] {
            let engine = makeEngine()
            let store = try makeSnapshotStore()
            let repository = DefaultAuthRepository(backend: SupportBackend(engine: engine),
                                                   snapshotStore: store, logger: ConsoleLogger())
            let token = makeFakeJWT(expDate: Date().addingTimeInterval(3600), accountID: 77)
            URLProtocolStub.requestHandler = { req in
                let path = req.url?.path ?? ""
                XCTAssertEqual(req.httpMethod, "POST")
                if path.contains("otp/email/request") {
                    return StubHTTPResponse(statusCode: 200, body: Data(#"{"code":0,"msg":"ok","data":{"otp_id":"challenge","expires_in":300}}"#.utf8))
                }
                XCTAssertTrue(path.contains(method == .email ? "otp/email/verify" : "auth/google/login"))
                let body = #"{"code":0,"msg":"ok","data":{"user_id":77,"access_token":"\#(token)","refresh_token":"refresh","expires_in":3600,"token_type":"Bearer","email":"walker@example.org"}}"#
                return StubHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            if method == .email {
                let challenge = try await repository.requestEmailOTP(email: "walker@example.org")
                XCTAssertEqual(challenge.otpID, "challenge")
                _ = try await repository.signInWithEmail(email: "walker@example.org", code: "123456", otpID: challenge.otpID)
            } else {
                _ = try await repository.signInWithGoogle(.init(authorizationCode: "code", codeVerifier: String(repeating: "x", count: 43), nonce: String(repeating: "n", count: 43)))
            }
            let saved = await store.load()
            XCTAssertEqual(saved?.accountID, 77)
            XCTAssertEqual(saved?.signInMethod, method)
            let header = try await engine.tokenStore().authorizationHeaderValue()
            XCTAssertEqual(header, "Bearer " + token)
        }
    }

    private func makeSnapshotStore() throws -> SessionSnapshotStore {
        try XCTUnwrap(SessionSnapshotStore(suiteName: suiteName))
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

    private func makeFakeJWT(expDate: Date, sub: String = "user", accountID: Int64? = nil) -> String {
        func base64URLEncode(_ data: Data) -> String {
            var str = data.base64EncodedString()
            str = str.replacingOccurrences(of: "+", with: "-")
            str = str.replacingOccurrences(of: "/", with: "_")
            str = str.replacingOccurrences(of: "=", with: "")
            return str
        }

        let header: [String: String] = ["alg": "none", "typ": "JWT"]
        var payload: [String: Any] = [
            "exp": Int(expDate.timeIntervalSince1970),
            "sub": sub
        ]
        payload["user_id"] = accountID
        let headerData = try! JSONSerialization.data(withJSONObject: header, options: [])
        let payloadData = try! JSONSerialization.data(withJSONObject: payload, options: [])
        return "\(base64URLEncode(headerData)).\(base64URLEncode(payloadData)).sig"
    }
}
