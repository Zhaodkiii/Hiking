import XCTest
@testable import HikingApp

nonisolated final class SupportAuthSessionInvalidationTests: XCTestCase {
    @MainActor
    func testCredentialsAndIdentityRoutesExcludeRawNetworkLogs() {
        for path in ["otp/phone/verify", "otp/email/request", "auth/session", "accounts/identities/change",
                     "deactivation", "device/register", "oss/sts/credentials", "files/register"] {
            XCTAssertNotNil(NetworkLogSanitizer.privateRoute(URL(string: "https://example.invalid/api/v1/\(path)/")))
        }
    }

    func test403DoesNotInvalidate() {
        XCTAssertFalse(
            SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: 403,
                backendCode: -1,
                message: "permission_denied"
            )
        )
    }

    func testBare401DoesNotInvalidate() {
        XCTAssertFalse(
            SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: 401,
                backendCode: nil,
                message: ""
            )
        )
    }

    func testAccessTokenFailureDoesNotInvalidate() {
        XCTAssertFalse(
            SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: 200,
                backendCode: nil,
                message: "token_not_valid"
            )
        )
    }

    func testDeviceSessionReplacedMessageInvalidates() {
        XCTAssertTrue(
            SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: 200,
                backendCode: 40105,
                message: "device_session_replaced"
            )
        )
    }

    func testRefreshOnlyInvalidatesWhenExplicitlyRejected() {
        for status in [403, 429, 500, 502] {
            XCTAssertFalse(SupportAuthSessionInvalidation.shouldInvalidate(
                statusCode: status, backendCode: 40102, message: "token_not_valid", isRefresh: true))
        }
        XCTAssertFalse(SupportAuthSessionInvalidation.shouldInvalidate(
            statusCode: 401, backendCode: 40101, message: "invalid_credentials", isRefresh: true))
        XCTAssertTrue(SupportAuthSessionInvalidation.shouldInvalidate(
            statusCode: 401, backendCode: 40102, message: "token_not_valid", isRefresh: true))
        XCTAssertTrue(SupportAuthSessionInvalidation.shouldInvalidate(
            statusCode: 401, backendCode: -1, message: "device_session_replaced"))
    }
}
