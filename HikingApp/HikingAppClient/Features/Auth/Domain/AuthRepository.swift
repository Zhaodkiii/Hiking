import Foundation

struct AppleSignInPayload: Sendable {
    let identityToken: String
    let authorizationCode: String?
    let nonce: String?
    let userIdentifier: String
    let email: String?
    let fullName: String?
}

struct PhoneOTPRequestContext: Sendable {
    let otpID: String
    let expiresIn: Int
}

nonisolated enum SessionValidation: Sendable, Equatable {
    case verified(UserSession)
    case retry
    case rejected(code: Int?, message: String)
    case superseded
}

nonisolated struct GoogleAuthorization: Sendable {
    let authorizationCode: String
    let codeVerifier: String
    let nonce: String
}

nonisolated struct GoogleLoginRequest: Encodable, Sendable {
    let authorizationCode: String
    let codeVerifier: String
    let nonce: String
    let bundleId: String
    let deviceId: String
    let deviceSecret: String
}

protocol AuthRepository: Sendable {
    func requestEmailOTP(email: String) async throws -> PhoneOTPRequestContext
    func signInWithEmail(email: String, code: String, otpID: String) async throws -> UserSession
    func signInWithGoogle(_ grant: GoogleAuthorization) async throws -> UserSession
    func validateSession() async -> SessionValidation
    func signInWithApple(payload: AppleSignInPayload) async throws -> UserSession
    func signInWithDevice() async throws -> UserSession
    func requestPhoneOTP(phoneNumber: String) async throws -> PhoneOTPRequestContext
    func signInWithPhoneOTP(phoneNumber: String, verificationCode: String, otpID: String) async throws -> UserSession
    func signOut(notifyServer: Bool) async throws
}
