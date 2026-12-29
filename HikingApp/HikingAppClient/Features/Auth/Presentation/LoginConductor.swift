import SwiftUI

private struct LoginForm<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.body).foregroundStyle(.secondary).monospacedDigit()
                }
                content()
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.horizontal, 26).padding(.top, 76).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(alignment: .top) {
            GeometryReader { size in
                // Keep the distant ridgeline, above the hiker, behind the form title.
                Image("LoginDawn").resizable()
                    .frame(width: size.size.width, height: 510)
                    .offset(y: -100)
                    .saturation(0.5).opacity(0.38)
            }
            .frame(height: 166).clipped()
            .mask(LinearGradient(colors: [.clear, .black, .clear], startPoint: .top, endPoint: .bottom))
            .ignoresSafeArea(edges: .top).accessibilityHidden(true)
        }
        .background(Color(uiColor: .systemBackground))
        .tint(.hikingPine)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PhoneLoginView: View {
    @ObservedObject var viewModel: LoginViewModel

    @State private var regions: [PhoneRegion] = defaultRegions
    @State private var chosenRegion: PhoneRegion
    @State private var phone: String = ""
    @State private var request = OTPFormAction()
    private var isRequesting: Bool { request.isRunning }
    @State private var otpId: String?
    @State private var isApplyingAutoRegion: Bool = false
    @FocusState private var isPhoneFocused: Bool

    init(viewModel: LoginViewModel) {
        self.viewModel = viewModel
        let country = SparkSystemInfo.shared.mostLikelyCountryCode
        let initial = defaultRegions.first { $0.countryCode == country }
            ?? defaultRegions.first { $0.countryCode == "CN" }
            ?? defaultRegions[0]
        _chosenRegion = State(initialValue: initial)
    }

    var body: some View {
        LoginForm(title: L10n.text("auth.login.phone_button"), subtitle: L10n.text("auth.phone.hero_subtitle")) {
            HStack(spacing: 12) {
                Menu {
                    ForEach(regions) { region in
                        Button("\(region.flag)  \(region.name)  \(region.dial)") {
                            chosenRegion = region
                            isPhoneFocused = true
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(chosenRegion.dial)
                        Image(systemName: "chevron.down").font(.caption)
                    }.frame(minHeight: 48).foregroundStyle(.primary)
                }
                .accessibilityLabel("\(chosenRegion.name) \(chosenRegion.dial)")
                Divider().frame(height: 22)
                TextField(L10n.text("auth.phone.placeholder"), text: $phone)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .focused($isPhoneFocused)
                    .accessibilityIdentifier("login.number")
                    .onChange(of: phone) { _, value in applyAutoRegionAndStripPrefixIfNeeded(value) }
                if !phone.isEmpty {
                    Button {
                        phone = ""
                        isPhoneFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel(L10n.ui("清空"))
                }
            }
            .font(.title3.monospacedDigit())
            .overlay(alignment: .bottom) { Divider() }
            .disabled(isRequesting)
            .onChange(of: phone) { request.clearError() }
            .onChange(of: chosenRegion.dial) { request.clearError() }
            OTPInlineError(message: request.issue)

            Button(action: requestOTP) {
                HStack {
                    if isRequesting { ProgressView().tint(.white) }
                    Text(L10n.text("auth.phone.send_otp")).font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Color(red: 0.04, green: 0.36, blue: 0.26), in: Capsule())
            }
            .buttonStyle(.plain)
            .opacity(phoneIsLikelyValid ? 1 : 0.48)
            .disabled(!phoneIsLikelyValid || isRequesting)
        }
        .onAppear { isPhoneFocused = true }
        .onDisappear { request.cancel() }
        .navigationDestination(isPresented: Binding(
            get: { otpId != nil },
            set: { if !$0 { otpId = nil } }
        )) {
            if let otpId {
                OTPVerifyView(viewModel: viewModel, destination: .phone(chosenRegion, phone), otpId: otpId)
            }
        }
    }

    private var phoneIsLikelyValid: Bool {
        let trimmed = phone.trimmingCharacters(in: .whitespaces)
        return trimmed.filter(\.isNumber).count >= 6
    }

    /// 如果用户粘贴了完整的国际手机号（例如 +861538... / 00861538... / 861538...）
    /// 自动匹配并选中对应的国家/地区，同时从输入框中移除国家码
    /// 只保留国内号码用于显示（例如 1538...）
    private func applyAutoRegionAndStripPrefixIfNeeded(_ raw: String) {
        guard isApplyingAutoRegion == false else { return }
        // OTP 发送中或已发出后，禁止自动改写手机号，
        // 防止 iOS 自动填充等副作用导致号码与已发 OTP 不一致。
        guard isRequesting == false, otpId == nil else { return }
        isApplyingAutoRegion = true
        defer { isApplyingAutoRegion = false }

        let detected = PhoneNumberNormalizer.detectRegionNumber(
            rawInput: raw,
            supportedDials: regions.map(\.dial)
        )
        guard let detected,
              let region = regions.first(where: { $0.dial == detected.dial }) else {
            return
        }

        chosenRegion = region
        phone = detected.nationalDigits
    }

    private func requestOTP() {
        guard phoneIsLikelyValid, !isRequesting else { return }
        isPhoneFocused = false
        let destination = LoginDestination.phone(chosenRegion, phone)
        request.run(.phoneOTPRequest) {
            otpId = try await viewModel.requestCode(for: destination).otpID
        }
    }
}

struct EmailLoginView: View {
    @ObservedObject var viewModel: LoginViewModel
    @State private var input = ""
    @State private var send = OTPFormAction()
    private var sending: Bool { send.isRunning }
    @State private var otpID: String?
    @FocusState private var focused: Bool

    private var address: String { input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var valid: Bool {
        address.count <= 254 && address.range(of: #"^[^@\s]+@[^@\s.]+(?:\.[^@\s.]+)+$"#, options: .regularExpression) != nil
    }

    var body: some View {
        LoginForm(title: L10n.text("auth.email.title"), subtitle: L10n.text("auth.email.subtitle")) {
            HStack {
                TextField(L10n.text("auth.email.placeholder"), text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.emailAddress).textContentType(.emailAddress)
                    .focused($focused).accessibilityIdentifier("login.address")
                    .submitLabel(.send).onSubmit(request)
                if !input.isEmpty {
                    Button { input = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel(L10n.ui("清空"))
                }
            }
            .frame(minHeight: 48).overlay(alignment: .bottom) { Divider() }.disabled(sending)
            .onChange(of: input) { send.clearError() }
            OTPInlineError(message: send.issue)
            Button(action: request) {
                HStack {
                    if sending { ProgressView().tint(.white) }
                    Text(L10n.text("auth.phone.send_otp")).font(.headline)
                }
                .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 54)
                .background(Color(red: 0.04, green: 0.36, blue: 0.26), in: Capsule())
            }.buttonStyle(.plain).opacity(valid ? 1 : 0.48).disabled(!valid || sending)
        }
        .onAppear { focused = true }
        .onDisappear { send.cancel() }
        .navigationDestination(item: $otpID) { id in
            OTPVerifyView(viewModel: viewModel, destination: .email(address), otpId: id)
        }
    }

    private func request() {
        guard valid, !sending else { return }
        focused = false
        let destination = LoginDestination.email(address)
        send.run(.phoneOTPRequest) {
            otpID = try await viewModel.requestCode(for: destination).otpID
        }
    }
}

enum LoginDestination {
    case phone(PhoneRegion, String)
    case email(String)

    var masked: String {
        switch self {
        case let .phone(region, number):
            let value = number.filter(\.isNumber)
            return region.dial + " " + value.prefix(3) + "****" + value.suffix(value.count >= 11 ? 4 : 2)
        case .email(let address):
            let parts = address.split(separator: "@")
            guard parts.count == 2 else { return "***" }
            return String(parts[0].prefix(1)) + "***@" + parts[1]
        }
    }

    var isEmail: Bool { if case .email = self { return true }; return false }
}

/// Owned by one navigation destination. An abandoned request must never publish
/// feedback, replace the current OTP or release a newer request's busy state.
@MainActor @Observable
final class OTPFormAction {
    private(set) var isRunning = false
    private(set) var issue: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func clearError() { issue = nil }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        clearError()
    }

    func run(
        _ scenario: AuthUserFacingErrorMapper.Scenario,
        onRejected: @escaping () -> Void = {},
        operation: @escaping @MainActor () async throws -> Void
    ) {
        guard !isRunning else { return }
        isRunning = true
        clearError()
        task = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    isRunning = false
                    task = nil
                }
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch {
                guard !Task.isCancelled, !AuthUserFacingErrorMapper.isCancelled(error) else { return }
                if scenario == .phoneOTPLogin, AuthUserFacingErrorMapper.verificationMessage(for: error) != nil {
                    onRejected()
                }
                issue = AuthUserFacingErrorMapper.message(for: error, scenario: scenario)
            }
        }
    }
}

struct OTPVerifyView: View {
    let destination: LoginDestination
    let submit: (String, String) async throws -> Void
    let resend: () async throws -> PhoneOTPRequestContext

    @State private var otpId: String
    @State private var code = ""
    @State private var action = OTPFormAction()
    @State private var countdown = 60
    @State private var resendAt = Date.now.addingTimeInterval(60)

    init(viewModel: LoginViewModel, destination: LoginDestination, otpId: String) {
        self.init(destination: destination, otpId: otpId) { code, id in
            try await viewModel.verifyCode(code, otpID: id, for: destination)
        } resend: {
            try await viewModel.requestCode(for: destination, resend: true)
        }
    }

    init(destination: LoginDestination, otpId: String,
         submit: @escaping (String, String) async throws -> Void,
         resend: @escaping () async throws -> PhoneOTPRequestContext) {
        self.destination = destination
        self.submit = submit
        self.resend = resend
        _otpId = State(initialValue: otpId)
    }

    var body: some View {
        LoginForm(title: L10n.text("auth.otp.title"),
                  subtitle: "\(L10n.text("auth.otp.sent_to")) \(destination.masked)") {
            VerificationCodeField(code: $code, length: 6, underlined: true,
                                  errorMessage: action.issue, onComplete: verify)
                .onChange(of: code) { _, value in
                    if !value.isEmpty { action.clearError() }
                }
                .disabled(action.isRunning)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if countdown > 0 {
                        Text("\(L10n.text("auth.otp.resend_countdown")) (\(countdown)s)")
                            .foregroundStyle(.secondary).monospacedDigit()
                    } else {
                        Button(L10n.text("auth.otp.resend"), action: resendOTP)
                    }
                    Spacer()
                    if action.isRunning {
                        ProgressView()
                    } else if code.count == 6 {
                        Button(L10n.text("auth.otp.verify_and_login"), action: verify)
                    }
                }
                .disabled(action.isRunning)
                .font(.subheadline).frame(minHeight: 44)
                Text(L10n.text(destination.isEmail ? "auth.email.hint" : "auth.otp.safety_hint")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onDisappear { action.cancel() }
        .task(id: resendAt) {
            while !Task.isCancelled {
                countdown = max(0, Int(ceil(resendAt.timeIntervalSinceNow)))
                if countdown == 0 { break }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func resendOTP() {
        guard countdown == 0 else { return }
        action.run(.phoneOTPResend) {
            let response = try await resend()
            try Task.checkCancellation()
            code = ""
            otpId = response.otpID
            countdown = 60
            resendAt = .now.addingTimeInterval(60)
        }
    }

    private func verify() {
        guard code.count == 6 else { return }
        let submitted = code
        let id = otpId
        action.run(.phoneOTPLogin, onRejected: { code = "" }) {
            try await submit(submitted, id)
        }
    }
}
