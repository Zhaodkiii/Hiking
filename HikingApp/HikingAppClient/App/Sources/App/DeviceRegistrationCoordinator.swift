import UIKit

enum DeviceRegistrationReason: String, Sendable {
    case guestColdLaunch
    case signedInColdLaunch
    case signedInForeground
}

@MainActor
final class DeviceRegistrationCoordinator {
    private let backend: SupportBackend
    private let logger: Logger
    private var lastRegisteredKey: String?
    private var isSubmissionSuspended = false
    private(set) var rejection: (code: Int?, message: String)?

    init(backend: SupportBackend, logger: Logger) {
        self.backend = backend
        self.logger = logger
    }

    func clearAuthenticatedDeviceState() {
        backend.deviceCache.clearAuthenticatedDeviceState()
    }

    func reset() {
        lastRegisteredKey = nil
        rejection = nil
        isSubmissionSuspended = false
    }

    func suspendPendingSubmissions() {
        isSubmissionSuspended = true
        logger.info("设备登记已暂停：鉴权失效处理中", module: .device)
    }

    func registerGuestDevice(reason: DeviceRegistrationReason) async {
        _ = await requestRegister(
            userID: nil,
            accountID: nil,
            authenticated: false,
            reason: reason
        )
    }

    @discardableResult
    func requestRegisterWithLimitedRetry(
        reason: DeviceRegistrationReason,
        session: UserSession,
        maxAttempts: Int = DeviceRegistrationBootstrapRetryPolicy.maxAttempts
    ) async -> DeviceRegistrationRequestOutcome {
        let attempts = max(1, maxAttempts)
        var lastOutcome: DeviceRegistrationRequestOutcome = .failedRetryable

        for attemptIndex in 0 ..< attempts {
            let backoff = DeviceRegistrationBootstrapRetryPolicy.backoffBeforeAttempt(attemptIndex)
            if backoff > 0 {
                logger.info(
                    "设备登记重试 backoffMs=\(backoff / 1_000_000) attempt=\(attemptIndex + 1)/\(attempts)",
                    module: .device
                )
                try? await Task.sleep(nanoseconds: backoff)
            }

            guard !Task.isCancelled else { return .failedRetryable }
            lastOutcome = await requestRegister(
                userID: session.userID,
                accountID: session.accountID,
                authenticated: true,
                reason: reason
            )
            switch lastOutcome {
            case .submitted, .skippedSameLaunchSubmission, .authSessionInvalidated:
                return lastOutcome
            case .failedRetryable:
                logger.warning(
                    "设备登记重试失败 attempt=\(attemptIndex + 1)/\(attempts) reason=\(reason.rawValue)",
                    module: .device
                )
            }
        }

        logger.warning(
            "设备登记重试已用尽 attempts=\(attempts) reason=\(reason.rawValue)",
            module: .device
        )
        return lastOutcome
    }

    private func requestRegister(
        userID: Int64?,
        accountID: Int64?,
        authenticated: Bool,
        reason: DeviceRegistrationReason
    ) async -> DeviceRegistrationRequestOutcome {
        if isSubmissionSuspended {
            logger.warning(
                "设备登记阶段失败 outcome=failed_retryable error=submission_suspended",
                module: .device
            )
            return .failedRetryable
        }

        let info = SupportSystemInfo.shared
        let key = "\(authenticated)-\(userID ?? 0)-\(info.installationDeviceID)"
        if key == lastRegisteredKey, reason != .signedInForeground {
            logger.info(
                "设备登记阶段跳过 outcome=skipped_same_launch_submission reason=\(reason.rawValue) accountID=\(accountID.map(String.init) ?? "-")",
                module: .device
            )
            return .skippedSameLaunchSubmission
        }

        logger.info(
            "设备登记阶段开始 reason=\(reason.rawValue) accountID=\(accountID.map(String.init) ?? "-")",
            module: .device
        )

        let request = DeviceRegistrationRequest(
            deviceID: info.installationDeviceID,
            userID: userID,
            appVersion: info.appVersion,
            buildVersion: info.buildVersion,
            bundleIdentifier: info.bundleIdentifier,
            bundleID: info.bundleIdentifier,
            platform: "ios",
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: info.deviceModel,
            deviceModelName: UIDevice.current.model,
            deviceName: UIDevice.current.name,
            screenSize: info.screenSize,
            screenScale: info.screenScale,
            timeZone: TimeZone.current.identifier,
            languageCode: Locale.current.language.languageCode?.identifier ?? "",
            regionCode: Locale.current.region?.identifier ?? "",
            countryCode: Locale.current.region?.identifier ?? "",
            isSimulator: info.isSimulator
        )

        logger.info(
            "设备登记提交 reasons=[\(reason.rawValue)] authenticated=\(authenticated)",
            module: .device
        )

        do {
            let response = try await backend.device.register(request, authenticated: authenticated)
            guard !Task.isCancelled else { return .failedRetryable }
            lastRegisteredKey = key
            logger.info(
                "设备登记成功 id=\(response.deviceID ?? info.installationDeviceID) created=\(response.registered.map(String.init(describing:)) ?? "-")",
                module: .device
            )
            logger.info(
                "设备登记阶段完成 outcome=submitted reason=\(reason.rawValue) accountID=\(accountID.map(String.init) ?? "-")",
                module: .device
            )
            return .submitted
        } catch {
            if Task.isCancelled || SupportCancellationClassifier.isCancellation(error) {
                let cancelReason = SupportCancellationClassifier.reason(for: error)
                logger.warning(
                    "设备登记阶段取消 reason=\(reason.rawValue) accountID=\(accountID.map(String.init) ?? "-") cancelledBy=\(cancelReason) phase=signedInDeviceRegistration",
                    module: .device
                )
                return .failedRetryable
            }

            if let failure = invalidationReason(error) {
                rejection = failure
                suspendPendingSubmissions()
                logger.warning(
                    "设备登记阶段失败 outcome=auth_session_invalidated reason=\(reason.rawValue) accountID=\(accountID.map(String.init) ?? "-") error=\(error.localizedDescription)",
                    module: .device
                )
                return .authSessionInvalidated
            }

            logger.error(
                "设备登记失败 outcome=failed_retryable reason=\(reason.rawValue) accountID=\(accountID.map(String.init) ?? "-") error=\(error.localizedDescription)",
                module: .device
            )
            return .failedRetryable
        }
    }

    private func invalidationReason(_ error: Error) -> (code: Int?, message: String)? {
        switch error {
        case let SupportNetworkError.refreshFailed(backend, cause):
            if let cause, let reason = invalidationReason(cause) { return reason }
            guard SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: 401, backendCode: backend?.code, message: backend?.msg ?? ""
            ) else { return nil }
            return (backend?.code, backend?.msg ?? "")
        case let SupportNetworkError.http(status, backend, _):
            guard SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: status, backendCode: backend?.code, message: backend?.msg ?? ""
            ) else { return nil }
            return (backend?.code, backend?.msg ?? "")
        case AuthTokenProviderError.missingTokens:
            return (nil, "missing_tokens")
        case let AuthTokenProviderError.refreshFailed(message, code):
            return (code, message)
        default: return nil
        }
    }
}
