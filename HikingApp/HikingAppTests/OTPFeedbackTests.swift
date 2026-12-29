import XCTest
import SwiftUI
import UIKit
@testable import HikingApp

nonisolated final class OTPFeedbackTests: XCTestCase {
    @MainActor private static func rejected() -> SupportNetworkError {
        .http(statusCode: 400, backend: BackendError(code: 40013, msg: "Invalid OTP", data: nil), data: Data())
    }

    @MainActor func testPasteKeepsOnlySixDecimalDigits() {
        XCTAssertEqual(VerificationCodeField.normalized("１２٣ 4-567", length: 6), "123456")
        XCTAssertEqual(VerificationCodeField.normalized("Ⅵ²🍎", length: 6), "")
    }

    @MainActor func testAccountsErrorNamesAreLocalizedAcrossAllOTPFlows() {
        for (key, names) in [
            "invalid_otp": ["Invalid OTP", "otp_otp_invalid", "target_otp_invalid"],
            "otp_expired": ["OTP expired", "otp_otp_expired", "target_otp_expired"],
            "otp_temporarily_locked": ["OTP temporarily locked"],
            "otp_already_used": ["OTP already used"],
            "otp_not_found": ["OTP not found"],
            "otp_unavailable": ["OTP unavailable"],
            "otp_sms_not_sent": ["OTP SMS not sent"]
        ] {
            for name in names {
                let error = SupportNetworkError.http(
                    statusCode: 400, backend: BackendError(code: 400, msg: name, data: nil), data: Data()
                )
                let message = AuthUserFacingErrorMapper.verificationMessage(for: error)
                XCTAssertEqual(message, L10n.text("api_error.msg." + key))
                XCTAssertNotEqual(message, "api_error.msg." + key)
            }
        }
        XCTAssertNil(AuthUserFacingErrorMapper.verificationMessage(for: SupportNetworkError.timeout))
    }

    @MainActor func testOneSubmitAndLocalErrorUntilEditingResumes() async throws {
        let action = OTPFormAction()
        var submissions = 0
        var rejected = 0
        for _ in 0..<2 {
            action.run(.phoneOTPLogin, onRejected: { rejected += 1 }) {
                submissions += 1
                throw Self.rejected()
            }
        }
        try await waitForCompletion(action)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(rejected, 1)
        XCTAssertEqual(action.issue, L10n.text("api_error.msg.invalid_otp"))
        action.clearError()
        XCTAssertNil(action.issue)
    }

    @MainActor func testTimeoutRetainsCodeAndCancellationIsSilent() async throws {
        let action = OTPFormAction()
        action.run(.phoneOTPLogin, onRejected: { XCTFail("Network failure should allow a retry") }) {
            throw SupportNetworkError.timeout
        }
        try await waitForCompletion(action)
        XCTAssertEqual(action.issue, L10n.text("auth.notification.network_unavailable"))
        action.run(.phoneOTPRequest) { throw SupportNetworkError.cancelled }
        try await waitForCompletion(action)
        XCTAssertNil(action.issue)
        action.run(.phoneOTPResend) {
            try? await Task.sleep(for: .milliseconds(500))
            throw Self.rejected()
        }
        await Task.yield()
        action.cancel()
        action.run(.phoneOTPRequest) { try await Task.sleep(for: .milliseconds(30)) }
        try await waitForCompletion(action)
        XCTAssertNil(action.issue)
    }

    @MainActor private func waitForCompletion(_ action: OTPFormAction) async throws {
        for _ in 0..<100 where action.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(action.isRunning)
    }

    /// Real SwiftUI form and native text input, no server or production accounts.
    @MainActor func testRejectedCodeIsClearedAndRefocusedWithScreenshot() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var submitted: [String] = []
        let form = OTPVerifyView(destination: .email("walker@example.invalid"), otpId: "sample") { code, id in
            XCTAssertEqual(id, "sample")
            submitted.append(code)
            try await Task.sleep(for: .milliseconds(50))
            throw Self.rejected()
        } resend: {
            XCTFail("Unexpected resend")
            throw CancellationError()
        }
        window.rootViewController = UIHostingController(rootView: NavigationStack { form })
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(400))
        let input = try XCTUnwrap(otpInput(in: window))
        input.insertText("123456")
        try await Task.sleep(for: .milliseconds(600))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Auth-OTP-Inline-Rejection"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(submitted, ["123456"])
        let retry = try XCTUnwrap(otpInput(in: window))
        XCTAssertEqual(retry.text, "")
        XCTAssertTrue(retry.isFirstResponder)
        retry.insertText("5")
        XCTAssertEqual(retry.text, "5")
    }

    @MainActor func testAccountVerificationWaitsForChallengeAndRestoresFocus() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        func card(sent: Bool) -> OTPVerificationCard {
            OTPVerificationCard(
                title: L10n.text("account_management.identity.reauth.otp.title"),
                subtitle: L10n.text("account_management.identity.reauth.otp.subtitle"),
                target: "w***@example.invalid",
                hasSentCode: sent,
                errorMessage: sent ? L10n.text("api_error.msg.invalid_otp") : nil,
                code: .constant(""),
                countdown: sent ? 30 : 0,
                onBack: {},
                onResend: {}
            )
        }
        let host = UIHostingController(rootView: card(sent: false))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(350))
        let pending = try XCTUnwrap(otpInput(in: window))
        XCTAssertFalse(pending.isFirstResponder)
        host.rootView = card(sent: true)
        try await Task.sleep(for: .milliseconds(400))
        let active = try XCTUnwrap(otpInput(in: window))
        XCTAssertTrue(active.isFirstResponder)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Account-OTP-Inline-Rejection"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testRejectedEmailInsideNativeSheetUsesOnlyInlineFeedback() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let assembly = NotificationAssembly.makeCore(logger: ConsoleLogger())
        let page = NotificationHostView(store: assembly.notificationStore) {
            NavigationStack {
                List { Label("个人资料", systemImage: "person.crop.circle") }
                    .navigationTitle("我的").navigationBarTitleDisplayMode(.inline)
            }
        }.environment(\.scenePhase, .active)
        let base = UIHostingController(rootView: page)
        window.rootViewController = base
        window.makeKeyAndVisible()
        defer {
            base.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let form = OTPVerifyView(destination: .email("walker@example.invalid"), otpId: "sample") { _, _ in
            try await Task.sleep(for: .milliseconds(70))
            throw Self.rejected()
        } resend: { throw CancellationError() }
        let sheet = UIHostingController(rootView: NavigationStack {
            form.toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") {}.labelStyle(.iconOnly)
                }
            }
        })
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        base.present(sheet, animated: false)
        try await Task.sleep(for: .milliseconds(520))
        let input = try XCTUnwrap(otpInput(in: sheet.view))
        input.insertText("123456")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertEqual(input.text, "")
        XCTAssertTrue(base.presentedViewController === sheet)
        XCTAssertNil(assembly.notificationStore.currentMessage)
        XCTAssertFalse(scene.windows.contains { $0 is FeedbackWindow && !$0.isHidden })
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Auth-Sheet-Inline-Rejection"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func otpInput(in view: UIView) -> UITextField? {
        if let input = view as? UITextField, input.textContentType == .oneTimeCode { return input }
        for child in view.subviews {
            if let input = otpInput(in: child) { return input }
        }
        return nil
    }
}
