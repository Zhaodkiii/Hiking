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
    @State private var isRequesting: Bool = false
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
        isRequesting = true
        Task { @MainActor in
            let full = PhoneNumberNormalizer.normalize(rawInput: phone, defaultDial: chosenRegion.dial).e164
            let response = await viewModel.sendOTP(phoneNumber: full)
            isRequesting = false
            if let response {
                otpId = response.otpID
            }
        }
    }
}

struct EmailLoginView: View {
    @ObservedObject var viewModel: LoginViewModel
    @State private var input = ""
    @State private var sending = false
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
        .navigationDestination(item: $otpID) { id in
            OTPVerifyView(viewModel: viewModel, destination: .email(address), otpId: id)
        }
    }

    private func request() {
        guard valid, !sending else { return }
        sending = true
        focused = false
        Task {
            otpID = await viewModel.sendEmailOTP(address)?.otpID
            sending = false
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
            return String(parts[0].prefix(1)) + "***@" + parts[1]
        }
    }

    var isEmail: Bool { if case .email = self { return true }; return false }
}

struct OTPVerifyView: View {
    @ObservedObject var viewModel: LoginViewModel
    let destination: LoginDestination

    @State var otpId: String
    @State private var code: String = ""
    @State private var isVerifying: Bool = false
    @State private var countdown: Int = 60

    @State private var isResending = false
    @State private var resendAt = Date.now.addingTimeInterval(60)

    var body: some View {
        LoginForm(title: L10n.text("auth.otp.title"),
                  subtitle: "\(L10n.text("auth.otp.sent_to")) \(destination.masked)") {
            VerificationCodeField(code: $code, length: 6, underlined: true, onComplete: verify)
                .disabled(isVerifying || isResending)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if countdown > 0 {
                        Text("\(L10n.text("auth.otp.resend_countdown")) (\(countdown)s)")
                            .foregroundStyle(.secondary).monospacedDigit()
                    } else {
                        Button(L10n.text("auth.otp.resend"), action: resendOTP)
                    }
                    Spacer()
                    if isVerifying || isResending {
                        ProgressView()
                    } else if code.count == 6 {
                        Button(L10n.text("auth.otp.verify_and_login"), action: verify)
                    }
                }
                .disabled(isVerifying || isResending)
                .font(.subheadline).frame(minHeight: 44)
                Text(L10n.text(destination.isEmail ? "auth.email.hint" : "auth.otp.safety_hint")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: resendAt) {
            while !Task.isCancelled {
                countdown = max(0, Int(ceil(resendAt.timeIntervalSinceNow)))
                if countdown == 0 { break }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func resendOTP() {
        guard !isResending, !isVerifying, countdown == 0 else { return }
        isResending = true
        Task { @MainActor in
            let response: PhoneOTPRequestContext?
            switch destination {
            case let .phone(region, phone):
                let full = PhoneNumberNormalizer.normalize(rawInput: phone, defaultDial: region.dial).e164
                response = await viewModel.sendOTP(phoneNumber: full, isResend: true)
            case .email(let address):
                response = await viewModel.sendEmailOTP(address, resend: true)
            }
            isResending = false
            if let response {
                code = ""
                otpId = response.otpID
                resendAt = .now.addingTimeInterval(60)
            }
        }
    }

    private func verify() {
        guard code.count == 6 else { return }
        guard !isVerifying, !isResending else { return }
        isVerifying = true
        Task { @MainActor in
            switch destination {
            case let .phone(region, phone):
                let full = PhoneNumberNormalizer.normalize(rawInput: phone, defaultDial: region.dial).e164
                await viewModel.phoneLogin(phoneNumber: full, verificationCode: code, otpId: otpId)
            case .email(let address):
                await viewModel.emailLogin(email: address, code: code, otpId: otpId)
            }
            isVerifying = false
        }
    }
}
