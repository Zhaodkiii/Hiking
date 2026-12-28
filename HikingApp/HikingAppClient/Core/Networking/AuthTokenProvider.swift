import Foundation
import Security

nonisolated struct AuthTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var tokenType: String
}

nonisolated enum AuthTokenProviderError: Error, LocalizedError, Sendable {
    case missingTokens
    case refreshFailed(message: String, code: Int?)
    case refreshTemporarilyUnavailable
    case invalidRefreshResponse

    var errorDescription: String? {
        switch self {
        case .missingTokens:
            return L10n.ui("当前未登录或认证信息缺失，请先登录后再重试。")
        case .refreshFailed:
            return L10n.ui("登录状态已过期，令牌刷新失败，请重新登录。")
        case .refreshTemporarilyUnavailable:
            return L10n.ui("当前网络或服务暂不可用，稍后将自动重试令牌刷新。")
        case .invalidRefreshResponse:
            return L10n.ui("服务端返回了无效的令牌刷新结果，请稍后重试。")
        }
    }
}

/// 兼容多种刷新成功 JSON：`access`/`refresh` 与 `access_token`/`refresh_token`/`token_type`。
nonisolated private struct TokenRefreshSuccessEnvelope: Decodable, Sendable {
    let access: String?
    let refresh: String?
    let accessToken: String?
    let refreshToken: String?
    let tokenType: String?


    nonisolated func resolvedTokens(fallbackRefreshToken: String) -> (access: String, refresh: String, tokenType: String)? {
        let accessString = access ?? accessToken
        guard let accessString else { return nil }
        let refreshString = refresh ?? refreshToken ?? fallbackRefreshToken
        let rawType = (tokenType ?? "Bearer").trimmingCharacters(in: .whitespacesAndNewlines)
        let type = rawType.isEmpty ? "Bearer" : rawType
        return (accessString, refreshString, type)
    }
}

/// Owns access/refresh tokens and performs refresh de-duping.
actor AuthTokenProvider {
    private let keychainService: String
    private let transport: SupportNetworkTransport
    private let baseURL: URL
    private let logger: Logger

    private let refreshPath: String = "/api/v1/auth/token/refresh/"

    // 登录代次只在账号生命周期边界变化。刷新轮换不改变代次。
    private var generation = UUID()
    private var cleared = false
    private var cachedTokens: AuthTokens?
    private var refreshTask: Task<AuthTokens, Error>?

    init(
        transport: SupportNetworkTransport,
        baseURL: URL,
        keychainService: String = "HikingApp.Auth",
        logger: Logger = ConsoleLogger()
    ) {
        self.transport = transport
        self.baseURL = baseURL
        self.keychainService = keychainService
        self.logger = logger
    }

    func sessionGeneration() -> UUID { generation }

    private func advanceGeneration() {
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
    }

    func commitLogin(_ tokens: AuthTokens, expected: UUID) throws {
        try Task.checkCancellation()
        guard expected == generation else { throw CancellationError() }
        setTokens(tokens)
    }

    func setTokens(_ tokens: AuthTokens) {
        advanceGeneration()
        cleared = false
        cachedTokens = tokens
        saveToKeychain(tokens)
    }

    @discardableResult
    func clearTokens(ifGeneration expected: UUID) -> Bool {
        guard expected == generation else { return false }
        clearTokens()
        return true
    }

    func clearTokens() {
        advanceGeneration()
        cleared = true
        cachedTokens = nil
        for key in Self.legacyKeys { keychainDelete(key) }
        keychainDelete(Self.bundleKey)
    }

    func authorizationHeaderValue(for expected: UUID? = nil) async throws -> String {
        let initial = expected ?? generation
        guard initial == generation else { throw CancellationError() }
        let tokens = try await validTokens()
        guard initial == generation else { throw CancellationError() }
        return "\(tokens.tokenType) \(tokens.accessToken)"
    }

    // 仅用于离线数据归属，不能作为云端授权证明。
    func hasMatchingIdentity(for accountID: Int64) -> Bool {
        guard let tokens = cachedTokens ?? loadFromKeychain(),
              let access = try? JWTExpParser.parseClaims(tokens.accessToken),
              let refresh = try? JWTExpParser.parseClaims(tokens.refreshToken) else { return false }
        return accountID > 0 && access.accountID == accountID && refresh.accountID == accountID
    }

    func hasStoredCredential(for accountID: Int64, now: Date = .now) -> Bool {
        guard let tokens = cachedTokens ?? loadFromKeychain(),
              let access = try? JWTExpParser.parseClaims(tokens.accessToken), access.accountID == accountID,
              let refresh = try? JWTExpParser.parseClaims(tokens.refreshToken), refresh.accountID == accountID else {
            return false
        }
        return access.expDate > now || refresh.expDate > now
    }

    /// Forces a refresh even if current access token is not yet near `expiresAt`.
    /// Used when the server rejects the token (e.g. 401).
    func forceRefreshTokens(for expected: UUID? = nil, rejectedHeader: String? = nil) async throws -> AuthTokens {
        let initial = expected ?? generation
        guard initial == generation else { throw CancellationError() }
        if let rejectedHeader, let tokens = cachedTokens,
           rejectedHeader != "\(tokens.tokenType) \(tokens.accessToken)" {
            // 另一请求已完成轮换，避免迟到的 401 再次刷新。
            return tokens
        }
        let result = try await refreshTokensDeDuplicated()
        guard initial == generation else { throw CancellationError() }
        return result
    }

    private func validTokens() async throws -> AuthTokens {
        guard let tokens = cachedTokens ?? loadFromKeychain() else {
            throw AuthTokenProviderError.missingTokens
        }
        cachedTokens = tokens
        guard shouldRefresh(tokens: tokens) else { return tokens }
        do {
            return try await refreshTokensDeDuplicated()
        } catch AuthTokenProviderError.refreshTemporarilyUnavailable where tokens.expiresAt > Date() {
            return tokens
        }
    }

    private func shouldRefresh(tokens: AuthTokens) -> Bool {
        // Refresh slightly before actual expiry to avoid edge races.
        let skew: TimeInterval = 30
        return Date().addingTimeInterval(skew) >= tokens.expiresAt
    }

    private func refreshTokensDeDuplicated() async throws -> AuthTokens {
        if let existing = refreshTask {
            return try await existing.value
        }

        guard let tokens = cachedTokens ?? loadFromKeychain() else {
            throw AuthTokenProviderError.missingTokens
        }

        let initial = generation
        let task = Task<AuthTokens, Error> {
            try await self.performRefresh(tokens.refreshToken, expected: initial)
        }
        refreshTask = task
        defer {
            if initial == generation { refreshTask = nil }
        }
        return try await task.value
    }

    private func performRefresh(_ refreshToken: String, expected: UUID) async throws -> AuthTokens {
        var urlRequest = URLRequest(url: url(for: refreshPath))
        urlRequest.timeoutInterval = 10
        urlRequest.httpMethod = SupportHTTPMethod.post.rawValue
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(RequestIdGenerator.make(), forHTTPHeaderField: "X-Request-ID")

        let (deviceId, bundleId) = await MainActor.run { () -> (String, String) in
            let systemInfo = SupportSystemInfo.shared
            return (systemInfo.installationDeviceID, systemInfo.bundleIdentifier)
        }
        let payload: [String: String] = [
            "refresh": refreshToken,
            "refresh_token": refreshToken,
            "device_id": deviceId,
            "bundle_id": bundleId,
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        logger.info(SupportNetworkingStrings.Auth.refreshing(), module: .auth)

        guard generation == expected else { throw CancellationError() }
        let response = try await transport.send(urlRequest)
        guard generation == expected else { throw CancellationError() }

        // Success: SimpleJWT 风格 { "access","refresh" } 或网关/账户服务常用 { "access_token","refresh_token","token_type" }。
        if (200...299).contains(response.httpResponse.statusCode) {
            do {
                let decoder = JSONDecoder.default
                let envelope = try decoder.decode(TokenRefreshSuccessEnvelope.self, from: response.data)
                guard let triple = envelope.resolvedTokens(fallbackRefreshToken: refreshToken) else {
                    logger.error("令牌刷新响应解析失败：缺少 access/access_token 字段。", module: .auth)
                    throw AuthTokenProviderError.invalidRefreshResponse
                }

                let claims = try JWTExpParser.parseClaims(triple.access)

                let previous = try JWTExpParser.parseClaims(refreshToken)
                let rotated = try JWTExpParser.parseClaims(triple.refresh)
                guard previous.accountID == claims.accountID, rotated.accountID == claims.accountID,
                      claims.expDate > Date(), triple.tokenType.lowercased() == "bearer" else {
                    throw AuthTokenProviderError.invalidRefreshResponse
                }

                let tokens = AuthTokens(
                    accessToken: triple.access,
                    refreshToken: triple.refresh,
                    expiresAt: claims.expDate,
                    tokenType: triple.tokenType
                )
                cachedTokens = tokens
                saveToKeychain(tokens)
                logger.info(SupportNetworkingStrings.Auth.refreshSucceeded(), module: .auth)
                return tokens
            } catch let error as AuthTokenProviderError {
                throw error
            } catch {
                logger.error("令牌刷新响应解析失败。", module: .auth)
                throw AuthTokenProviderError.invalidRefreshResponse
            }
        }

        // Error shape fallback: { "code":..., "msg":..., "data":... }
        let statusCode = response.httpResponse.statusCode
        let backendError: BackendError?
        do {
            let decoded = try JSONDecoder.default.decode(BackendError.self, from: response.data)
            backendError = decoded
            logger.error("令牌刷新 HTTP 错误：code=\(decoded.code)", module: .auth)
        } catch {
            backendError = nil
            logger.error("令牌刷新 HTTP 错误：status=\(statusCode)，响应体无法解析为 BackendError", module: .auth)
        }

        // 仅在响应体可解析且业务码/msg 明确为鉴权失效时清理 token；仅凭 HTTP 状态或网关/HTML 错误页时保留本地登录态。
        if let backend = backendError, statusCode == 401,
           SupportAuthSessionInvalidation.shouldInvalidate(statusCode: statusCode, backendCode: backend.code,
                                                            message: backend.msg, isRefresh: true) {
            clearTokens()
            logger.error(SupportNetworkingStrings.Auth.refreshFailed(), module: .auth)
            SupportAuthSessionInvalidation.postIfNeeded(
                statusCode: statusCode,
                backendCode: backend.code,
                message: backend.msg,
                source: "AuthTokenProvider.performRefresh", generation: generation, isRefresh: true
            )
            throw AuthTokenProviderError.refreshFailed(message: backend.msg, code: backend.code)
        } else {
            if let backend = backendError {
                logger.warning(
                    "令牌刷新失败：HTTP \(statusCode) code=\(backend.code)，未判定为明确鉴权失效，保留本地 token。",
                    module: .auth
                )
            } else {
                logger.warning("令牌刷新临时失败（HTTP \(statusCode)），保留本地 token。", module: .auth)
            }
            throw AuthTokenProviderError.refreshTemporarilyUnavailable
        }
    }

    /// 用于绕过 SupportNetworkEngine 的文件和路线请求。第二次 401 仍识别替换，但不再重试。
    func handleUnauthorized(data: Data, generation expected: UUID, header: String?, canRetry: Bool) async throws {
        guard generation == expected else { throw CancellationError() }
        if let backend = try? JSONDecoder().decode(BackendError.self, from: data),
           SupportAuthSessionInvalidation.shouldInvalidate(statusCode: 401, backendCode: backend.code, message: backend.msg) {
            invalidateIfNeeded(backend, status: 401, expected: expected)
            throw SupportNetworkError.http(statusCode: 401, backend: backend, data: data)
        }
        if canRetry {
            _ = try await forceRefreshTokens(for: expected, rejectedHeader: header)
        }
    }

    func invalidateIfNeeded(_ error: BackendError, status: Int, expected: UUID) {
        guard expected == generation,
              SupportAuthSessionInvalidation.shouldInvalidate(statusCode: status, backendCode: error.code,
                                                               message: error.msg) else { return }
        clearTokens()
        SupportAuthSessionInvalidation.postIfNeeded(statusCode: status, backendCode: error.code,
            message: error.msg, source: "SupportNetworkEngine", generation: generation)
    }

    private func url(for path: String) -> URL {
        // Preserve the deployment prefix and Django's required trailing slash.
        baseURL.appending(path: path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }

    // MARK: - Keychain

    private static let legacyKeys = ["accessToken", "refreshToken", "expiresAt", "tokenType"]
    private static let bundleKey = "auth.tokens.v2"

    private func loadFromKeychain() -> AuthTokens? {
        guard !cleared else { return nil }
        if let value = keychainGet(Self.bundleKey) {
            return try? JSONDecoder().decode(AuthTokens.self, from: Data(value.utf8))
        }
        // 已安装版本首次读取兼容原来的四项，下一次写入时整体替换。
        guard
            let accessToken = keychainGet("accessToken"),
            let refreshToken = keychainGet("refreshToken"),
            let tokenType = keychainGet("tokenType"),
            let expiresAtSeconds = keychainGet("expiresAt"),
            let seconds = Double(expiresAtSeconds)
        else { return nil }

        return AuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date(timeIntervalSince1970: seconds),
            tokenType: tokenType
        )
    }

    private func saveToKeychain(_ tokens: AuthTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: Self.bundleKey
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        if status == errSecSuccess {
            for key in Self.legacyKeys { keychainDelete(key) }
        } else {
            logger.error("Keychain 持久化令牌失败 status=\(status)", module: .auth)
        }
    }

    private func keychainGet(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func keychainDelete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
