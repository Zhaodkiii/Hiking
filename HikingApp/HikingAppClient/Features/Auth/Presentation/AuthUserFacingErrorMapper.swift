import AuthenticationServices
import Foundation

enum AuthViewModelError: LocalizedError {
    case invalidAppleCredential
    case missingIdentityToken

    var errorDescription: String? {
        switch self {
        case .invalidAppleCredential:
            return L10n.text("auth.error.apple_credential_invalid")
        case .missingIdentityToken:
            return L10n.text("auth.error.apple_identity_token_missing")
        }
    }
}

enum AuthUserFacingErrorMapper {
    enum Scenario: Sendable {
        case google
        case appleSignIn
        case deviceSignIn
        case phoneOTPRequest
        case phoneOTPResend
        case phoneOTPLogin
    }

    static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return true }
        if let network = error as? SupportNetworkError {
            switch network {
            case .cancelled: return true
            case .transport(let underlying): return underlying.code == .cancelled
            default: break
            }
        }
        return false
    }

    /// The accounts service returns both human-readable errors ("Invalid OTP")
    /// and machine codes ("otp_otp_invalid") depending on the verification flow.
    static func verificationMessage(for error: Error) -> String? {
        guard case .http(_, let backend?, _) = error as? SupportNetworkError else { return nil }
        switch backend.msg.lowercased().replacingOccurrences(of: " ", with: "_") {
        case "invalid_otp", "otp_otp_invalid", "target_otp_invalid":
            return L10n.text("api_error.msg.invalid_otp")
        case "otp_expired", "otp_otp_expired", "target_otp_expired":
            return L10n.text("api_error.msg.otp_expired")
        case "otp_already_used": return L10n.text("api_error.msg.otp_already_used")
        case "otp_not_found": return L10n.text("api_error.msg.otp_not_found")
        case "otp_unavailable": return L10n.text("api_error.msg.otp_unavailable")
        case "otp_sms_not_sent": return L10n.text("api_error.msg.otp_sms_not_sent")
        case "otp_temporarily_locked": return L10n.text("api_error.msg.otp_temporarily_locked")
        default: return nil
        }
    }

    static func isAppleSignInCancelled(_ error: Error) -> Bool {
        if let authError = error as? ASAuthorizationError {
            return authError.code == .canceled
        }
        let nsError = error as NSError
        return nsError.domain == ASAuthorizationError.errorDomain
            && nsError.code == ASAuthorizationError.canceled.rawValue
    }

    static func message(for error: Error, scenario: Scenario) -> String {
        if isNetworkUnavailable(error) {
            return L10n.text("auth.notification.network_unavailable")
        }

        if let message = verificationMessage(for: error) { return message }

        if let credentialMessage = (error as? AuthViewModelError)?.errorDescription {
            return credentialMessage
        }

        if let networkError = error as? SupportNetworkError {
            return message(for: networkError, scenario: scenario)
        }

        return fallback(for: scenario)
    }

    private static func message(for networkError: SupportNetworkError, scenario: Scenario) -> String {
        switch networkError {
        case .transport:
            return L10n.text("auth.notification.network_unavailable")
        case .http(let statusCode, let backend, _):
            if scenario == .google, [40191, 40192, 40392, 50371].contains(backend?.code ?? -1) {
                return fallback(for: scenario)
            }
            let backendMessage = BackendErrorLocalizer.message(for: backend, statusCode: statusCode)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if scenario == .deviceSignIn {
                if let mapped = deviceLoginMessage(backend: backend, statusCode: statusCode) {
                    return mapped
                }
            }
            if backendMessage.isEmpty == false, isSafeUserFacingBackendMessage(backendMessage) {
                return backendMessage
            }
            return fallback(for: scenario)
        case .cancelled, .invalidResponse, .decoding, .refreshFailed, .timeout:
            return fallback(for: scenario)
        }
    }

    static func isNetworkUnavailable(_ error: Error) -> Bool {
        if let networkError = error as? SupportNetworkError {
            switch networkError {
            case .transport, .timeout:
                return true
            default:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// 避免把 requestId、堆栈等技术信息直接展示给用户。
    private static func isSafeUserFacingBackendMessage(_ message: String) -> Bool {
        let lowered = message.lowercased()
        if lowered.contains("_") || lowered.contains("://") || lowered.count > 200 { return false }
        let blockedMarkers = ["requestid", "request_id", "trace", "stack", "token", "exception"]
        return blockedMarkers.contains { lowered.contains($0) } == false
    }

    private static func deviceLoginMessage(backend: BackendError?, statusCode: Int) -> String? {
        let code = backend?.code
        let msg = (backend?.msg ?? "").lowercased()
        if code == 40161 || msg.contains("device_credential_invalid") {
            return L10n.text("auth.device.credential_invalid")
        }
        if code == 42361 || msg.contains("device_credential_locked") || msg.contains("device_login_temporarily_locked") {
            return L10n.text("auth.device.login_failed")
        }
        if code == 40061 || code == 40062 || code == 40063 {
            return L10n.text("auth.device.data_recovery_warning")
        }
        if statusCode == 401 || statusCode == 403 || statusCode == 409 || statusCode == 423 || statusCode == 503 {
            return L10n.text("auth.device.login_failed")
        }
        return nil
    }

    private static func fallback(for scenario: Scenario) -> String {
        switch scenario {
        case .google: return L10n.text("auth.google.failed")
        case .appleSignIn:
            return L10n.text("auth.notification.apple_sign_in_failed")
        case .deviceSignIn:
            return L10n.text("auth.device.login_failed")
        case .phoneOTPRequest:
            return L10n.text("auth.notification.otp_send_failed")
        case .phoneOTPResend:
            return L10n.text("auth.notification.otp_resend_failed")
        case .phoneOTPLogin:
            return L10n.text("auth.notification.phone_login_failed")
        }
    }
}
