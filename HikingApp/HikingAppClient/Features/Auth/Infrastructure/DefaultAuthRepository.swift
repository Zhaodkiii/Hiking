import Foundation
import UIKit

enum AuthFeatureError: LocalizedError {
    case missingAppleUserIdentifier
    case deviceCredentialUnavailable

    var errorDescription: String? {
        switch self {
        case .missingAppleUserIdentifier:
            return L10n.text("auth.error.apple_user_identifier_missing")
        case .deviceCredentialUnavailable:
            return L10n.text("auth.device.credential_invalid")
        }
    }
}

/// 认证仓储：
/// 负责桥接远端认证、会话快照存储与本地首屏数据初始化。
final class DefaultAuthRepository: AuthRepository {
    private let backend: SupportBackend
    private let snapshotStore: SessionSnapshotStore
    private let logger: Logger

    init(
        backend: SupportBackend,
        snapshotStore: SessionSnapshotStore = SessionSnapshotStore(),
        logger: Logger = ConsoleLogger()
    ) {
        self.backend = backend
        self.snapshotStore = snapshotStore
        self.logger = logger
    }

    /// Only the remote session endpoint can grant cloud access. A cached profile is never proof.
    func validateSession() async -> SessionValidation {
        let revision = await snapshotStore.revision
        let provider = backend.tokenProvider()
        let generation = await provider.sessionGeneration()
        guard let cached = await snapshotStore.load() else { return .superseded }

        do {
            _ = try await provider.authorizationHeaderValue(for: generation)
            try Task.checkCancellation()
            let remote = try await backend.auth.fetchCurrentSession()
            guard !Task.isCancelled, await provider.sessionGeneration() == generation else { return .superseded }
            guard Int64(remote.userId) == cached.accountID else {
                // A new login commits its tokens before persisting its snapshot.
                // A stale snapshot must never revoke that new account.
                guard await provider.hasMatchingIdentity(for: cached.accountID) else { return .superseded }
                throw AuthTokenProviderError.refreshFailed(message: "account_mismatch", code: nil)
            }
            let updated = mergeCurrentSession(remote, into: cached)
            guard try await snapshotStore.replace(updated, ifRevision: revision) else { return .superseded }
            return .verified(updated)
        } catch {
            guard !Task.isCancelled else { return .superseded }
            let rejection: (Int?, String)
            switch error {
            case AuthTokenProviderError.missingTokens:
                rejection = (nil, "missing_tokens")
            case let AuthTokenProviderError.refreshFailed(message, code):
                rejection = (code, message)
            case let SupportNetworkError.http(status, backend, _)
                where SupportAuthSessionInvalidation.shouldInvalidate(
                    statusCode: status, backendCode: backend?.code, message: backend?.msg ?? ""
                ):
                rejection = (backend?.code, backend?.msg ?? "")
            default:
                // Transport, HTTP gateways and malformed responses do not revoke the login.
                return .retry
            }
            guard await snapshotStore.clear(ifRevision: revision) else { return .superseded }
            if await provider.clearTokens(ifGeneration: generation) {
                backend.deviceCache.clearAuthenticatedDeviceState()
            }
            return .rejected(code: rejection.0, message: rejection.1)
        }
    }

    func signInWithApple(payload: AppleSignInPayload) async throws -> UserSession {
        let userIdentifier = payload.userIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard userIdentifier.isEmpty == false else {
            throw AuthFeatureError.missingAppleUserIdentifier
        }

        let bundleId = Bundle.main.bundleIdentifier ?? "HikingApp"
        let deviceId = try SupportKeychain.getOrCreatePersistentDeviceID()
        let deviceSecret = SupportKeychain.loadDeviceSecret() ?? ""

        let context: SupportAuthAPI.AuthenticatedUserContext
        do {
            context = try await backend.auth.loginWithApple(
                identityToken: payload.identityToken,
                authorizationCode: payload.authorizationCode,
                nonce: payload.nonce,
                user: userIdentifier,
                email: payload.email,
                fullName: payload.fullName,
                bundleId: bundleId,
                deviceId: deviceId,
                deviceSecret: deviceSecret
            )
        } catch let error as SupportNetworkError where Self.isUnregisteredDeviceCredential(error) {
            // Keychain 可能保留了旧安装/旧服务端环境的 secret；服务端明确表示
            // 当前设备凭证不存在时，Apple 正式账号登录可以不依赖游客凭证。
            SupportKeychain.deleteDeviceSecret()
            logger.warning(
                "认证仓储：Apple 登录发现本地 device_secret 未在服务端登记，清除后使用无设备凭证重试",
                module: .auth
            )
            context = try await backend.auth.loginWithApple(
                identityToken: payload.identityToken,
                authorizationCode: payload.authorizationCode,
                nonce: payload.nonce,
                user: userIdentifier,
                email: payload.email,
                fullName: payload.fullName,
                bundleId: bundleId,
                deviceId: deviceId,
                deviceSecret: ""
            )
        }
        logger.info(
            "认证仓储：Apple 登录远端上下文已返回 userId=\(context.userId) isPro=\(context.isPro) isNewUser=\(context.isNewUser)",
            module: .auth
        )

        let normalizedEmail = (payload.email ?? context.email ?? "apple_\(userIdentifier)@privaterelay.appleid.com")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let displayName = {
            let backendName = context.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if backendName.isEmpty == false { return backendName }
            let preferred = payload.fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if preferred.isEmpty == false { return preferred }
            return L10n.text("auth.apple.default_display_name")
        }()

        let signedInAt = Date()
        let session = UserSession(
            accountID: Int64(context.userId),
            email: normalizedEmail,
            displayName: displayName,
            signedInAt: signedInAt,
            signInMethod: parseSignInMethod(context.signInMethod) ?? .apple,
            isPro: context.isPro,
            isNewUser: context.isNewUser,
            isDeviceAccount: context.isDeviceAccount
        )

        try await snapshotStore.save(session)
        backend.deviceCache.cacheLastLoggedInAccountID(session.accountID)
        await verifySnapshotAfterSave(expectedAccountID: session.accountID, signInMethod: "apple")
        logger.info(
            "用户已通过 Apple 登录，session 已保存 accountID=\(session.accountID) resolution=\(context.accountResolution?.rawValue ?? "-")",
            module: .auth
        )
        return session
    }

    func signInWithDevice() async throws -> UserSession {
        let bundleId = Bundle.main.bundleIdentifier ?? "HikingApp"
        let deviceId: String
        do {
            deviceId = try SupportKeychain.getOrCreatePersistentDeviceID()
        } catch {
            throw AuthFeatureError.deviceCredentialUnavailable
        }
        let deviceSecret: String
        do {
            deviceSecret = try SupportKeychain.getOrCreateDeviceSecret()
        } catch {
            throw AuthFeatureError.deviceCredentialUnavailable
        }

        let context = try await backend.auth.loginWithDevice(
            bundleId: bundleId,
            deviceId: deviceId,
            deviceSecret: deviceSecret
        )
        logger.info(
            "认证仓储：设备登录远端上下文已返回 userId=\(context.userId) resolution=\(context.accountResolution?.rawValue ?? "-")",
            module: .auth
        )

        let session = UserSession(
            accountID: Int64(context.userId),
            email: (context.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            displayName: (context.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            signedInAt: Date(),
            signInMethod: .device,
            isPro: context.isPro,
            isNewUser: context.isNewUser,
            isDeviceAccount: context.isDeviceAccount
        )

        try await snapshotStore.save(session)
        backend.deviceCache.cacheLastLoggedInAccountID(session.accountID)
        await verifySnapshotAfterSave(expectedAccountID: session.accountID, signInMethod: "device")
        logger.info("用户已通过设备账户登录，session 已保存 accountID=\(session.accountID)", module: .auth)
        return session
    }

    func requestEmailOTP(email: String) async throws -> PhoneOTPRequestContext {
        let result = try await backend.otp.requestEmailOTP(email: email,
            bundleID: Bundle.main.bundleIdentifier ?? "", deviceID: SupportKeychain.getOrCreatePersistentDeviceID())
        return PhoneOTPRequestContext(otpID: result.otpID, expiresIn: result.expiresIn ?? 300)
    }

    func signInWithEmail(email: String, code: String, otpID: String) async throws -> UserSession {
        let result = try await backend.otp.verifyEmailOTP(otpID: otpID, email: email, code: code,
            bundleID: Bundle.main.bundleIdentifier ?? "", deviceID: SupportKeychain.getOrCreatePersistentDeviceID(),
            deviceSecret: SupportKeychain.loadDeviceSecret() ?? "")
        return try await saveIdentity(result, method: .email)
    }

    func signInWithGoogle(_ grant: GoogleAuthorization) async throws -> UserSession {
        let result = try await backend.otp.verifyGoogle(GoogleLoginRequest(
            authorizationCode: grant.authorizationCode, codeVerifier: grant.codeVerifier, nonce: grant.nonce,
            bundleId: Bundle.main.bundleIdentifier ?? "", deviceId: SupportKeychain.getOrCreatePersistentDeviceID(),
            deviceSecret: SupportKeychain.loadDeviceSecret() ?? ""))
        return try await saveIdentity(result, method: .google)
    }

    private func saveIdentity(_ result: SupportOTPAPI.OTPVerifyResult, method: UserSession.SignInMethod) async throws -> UserSession {
        let session = UserSession(accountID: result.userId, email: result.email ?? "",
            displayName: result.displayName ?? result.email ?? "Google", signedInAt: Date(),
            signInMethod: method, isPro: result.isPro ?? false, isNewUser: result.isNewUser ?? false,
            isDeviceAccount: result.isDeviceAccount ?? false)
        try await snapshotStore.save(session)
        backend.deviceCache.cacheLastLoggedInAccountID(session.accountID)
        await verifySnapshotAfterSave(expectedAccountID: session.accountID, signInMethod: method.rawValue)
        return session
    }

    func requestPhoneOTP(phoneNumber: String) async throws -> PhoneOTPRequestContext {
        let bundleId = Bundle.main.bundleIdentifier ?? "HikingApp"
        let deviceId = try SupportKeychain.getOrCreatePersistentDeviceID()
        let result = try await backend.otp.requestPhoneOTP(
            phoneNumber: phoneNumber,
            bundleId: bundleId,
            deviceId: deviceId
        )
        return PhoneOTPRequestContext(
            otpID: result.otpId,
            expiresIn: result.expiresIn ?? 300
        )
    }

    func signInWithPhoneOTP(phoneNumber: String, verificationCode: String, otpID: String) async throws -> UserSession {
        let bundleId = Bundle.main.bundleIdentifier ?? "HikingApp"
        let deviceId = try SupportKeychain.getOrCreatePersistentDeviceID()
        let deviceSecret = SupportKeychain.loadDeviceSecret() ?? ""

        let result = try await backend.otp.verifyPhoneOTP(
            otpId: otpID,
            phoneNumber: phoneNumber,
            code: verificationCode,
            bundleId: bundleId,
            deviceId: deviceId,
            deviceSecret: deviceSecret
        )
        logger.info(
            "认证仓储：手机号 OTP 远端响应已返回 userId=\(result.userId) isPro=\(result.isPro ?? false) isNewUser=\(result.isNewUser ?? false)",
            module: .auth
        )

        let normalizedPhone = result.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = result.displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? (result.displayName ?? normalizedPhone)
            : normalizedPhone
        let signedInAt = Date()
        let session = UserSession(
            accountID: Int64(result.userId),
            email: normalizedPhone,
            displayName: displayName,
            signedInAt: signedInAt,
            signInMethod: parseSignInMethod(result.signInMethod) ?? .phone,
            isPro: result.isPro ?? false,
            isNewUser: result.isNewUser ?? false,
            isDeviceAccount: result.isDeviceAccount ?? false
        )

        try await snapshotStore.save(session)
        backend.deviceCache.cacheLastLoggedInAccountID(session.accountID)
        await verifySnapshotAfterSave(expectedAccountID: session.accountID, signInMethod: "phone")
        logger.info(
            "用户已通过手机号验证码登录，session 已保存 accountID=\(session.accountID) resolution=\(result.accountResolution ?? "-")",
            module: .auth
        )
        return session
    }

    func signOut(notifyServer: Bool) async throws {
        logger.info("认证仓储：开始登出，清理当前设备会话", module: .auth)
        let provider = backend.tokenProvider()
        let generation = await provider.sessionGeneration()
        // Persist local intent before waiting for the network, even when killed during logout.
        await snapshotStore.clear()
        do {
            if notifyServer {
                if let push = NoticeHub.shared.current, push.transport.generation == generation {
                    await push.unregister()
                }
                try await backend.auth.logout(generation: generation)
            }
        } catch {
            logger.warning("认证仓储：服务端登出失败，继续清理本地会话", module: .auth)
        }
        if await provider.clearTokens(ifGeneration: generation) {
            backend.deviceCache.clearAuthenticatedDeviceState()
        }
        logger.info("用户已登出（保留 lastLoggedInAccountID）", module: .auth)
    }

    /// 登录/刷新写快照后立即读回，便于发现 save 失败或读写时序问题。
    private func verifySnapshotAfterSave(expectedAccountID: Int64, signInMethod: String) async {
        guard let persisted = await snapshotStore.load() else {
            logger.error(
                "认证仓储：\(signInMethod) 登录 save 后快照仍不可读 accountID=\(expectedAccountID)（AppSessionStore 若已 signedIn 将产生分裂）",
                module: .auth
            )
            return
        }
        guard persisted.accountID == expectedAccountID else {
            logger.error(
                "认证仓储：\(signInMethod) 登录 save 后快照 accountID=\(persisted.accountID) 与预期 \(expectedAccountID) 不一致",
                module: .auth
            )
            return
        }
    }

    private func mergeCurrentSession(
        _ remote: SupportAuthAPI.CurrentSessionResult,
        into cached: UserSession
    ) -> UserSession {
        let accountID = Int64(remote.userId)
        let email = (remote.email ?? cached.email).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedEmail = email.isEmpty ? cached.email : email

        let remoteDisplayName = remote.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayName = remoteDisplayName.isEmpty ? cached.displayName : remoteDisplayName

        let signInMethod = parseSignInMethod(remote.signInMethod) ?? cached.signInMethod

        return UserSession(
            accountID: accountID,
            email: resolvedEmail,
            displayName: displayName,
            signedInAt: cached.signedInAt,
            signInMethod: signInMethod,
            isPro: remote.isPro ?? false,
            isNewUser: remote.isNewUser ?? cached.isNewUser,
            isDeviceAccount: remote.isDeviceAccount ?? cached.isDeviceAccount
        )
    }

    private static func isUnregisteredDeviceCredential(_ error: SupportNetworkError) -> Bool {
        guard case .http(let statusCode, let backend, _) = error else { return false }
        guard statusCode == 401 else { return false }
        return backend?.code == 40162 || backend?.msg == "device_credential_not_registered"
    }

    private func parseSignInMethod(_ raw: String?) -> UserSession.SignInMethod? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "device":
            return .device
        case "apple":
            return .apple
        case "google":
            return .google
        case "phone":
            return .phone
        case "email":
            return .email
        default:
            return nil
        }
    }
}
