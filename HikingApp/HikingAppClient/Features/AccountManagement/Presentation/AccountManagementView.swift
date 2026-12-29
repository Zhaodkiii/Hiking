import AuthenticationServices
import SwiftUI

struct AccountManagementView: View {
    @StateObject var viewModel: AccountManagementViewModel
    let session: UserSession
    let cloudReady: Bool
    let offline: Bool
    let pendingCount: Int
    let hasActivity: Bool

    private var signOutExplanation: String {
        var lines = [L10n.ui("退出后，需重新登录此账号才能查看本机保留的个人记录。")]
        if hasActivity { lines.append(L10n.ui("当前徒步将暂停，草稿保留在本机。")) }
        if pendingCount > 0 { lines.append(L10n.ui("另有 {1} 条轨迹变更等待同步。", "\(pendingCount)")) }
        if offline { lines.append(L10n.ui("当前离线，仅退出本机，无法通知服务器。")) }
        return lines.joined(separator: "\n")
    }

    @State private var showSignOutConfirm = false
    @State private var showAdvancedOptions = false
    @State private var showDeactivation = false
    @State private var copied = false

    var body: some View {
        ZStack {
            List {
                if !cloudReady {
                    Label(L10n.ui("暂时无法连接账户服务，仍可退出本机登录。"), systemImage: "icloud.slash")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else if let profile = viewModel.profile {
                    accountInfoSection(profile)
                } else if viewModel.isLoadingProfile {
                    ProgressView()
                        .padding(.top, 48)
                }

                if cloudReady, let identityList = viewModel.identityList {
                    identitySection(identityList)
                } else if viewModel.isLoadingIdentities {
                    ProgressView(L10n.text("account_management.identity.loading"))
                        .padding(.top, 8)
                }

                Section(L10n.ui("安全管理")) {
                    if let profile = viewModel.profile {
                        SettingRow(icon: "clock", title: L10n.ui("最近登录"),
                                   detail: profile.signedInAt.formatted(.dateTime.month().day().hour().minute()))
                    }
                    if cloudReady {
                        DisclosureGroup(isExpanded: $showDeactivation) {
                            dangerSection
                        } label: {
                            SettingRow(icon: "person.badge.minus", title: L10n.ui("注销账号"))
                        }
                    }
                }
                Section {
                    Button(role: .destructive) { showSignOutConfirm = true } label: {
                        HStack {
                            Text(L10n.text("settings.sign_out")).foregroundStyle(.red)
                            if viewModel.isSigningOut { ProgressView() }
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .accessibilityHint(L10n.text("account_management.sign_out.subtitle"))
                }
            }
            .settingsSurface()
            .accessibilityHidden(viewModel.flowState.isOverlayPresented || viewModel.identityFlowState.isOverlayPresented)
            .safeAreaInset(edge: .bottom) {
                if let message = viewModel.errorMessage {
                    HStack(spacing: 12) {
                        OTPInlineError(message: message)
                        if viewModel.profile == nil && cloudReady {
                            Button(L10n.ui("重试")) {
                                Task { await viewModel.load(session: session) }
                            }
                            .disabled(viewModel.isLoadingProfile)
                        }
                        Button(action: viewModel.clearError) {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(L10n.ui("关闭"))
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.regularMaterial)
                }
            }

            if viewModel.flowState.isOverlayPresented {
                deactivationOverlay
            }

            if viewModel.identityFlowState.isOverlayPresented {
                identityOverlay
            }
        }
        .navigationTitle(L10n.ui("账号与安全"))
        .tint(SettingsTheme.accent)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(viewModel.isSigningOut)
        .navigationBarBackButtonHidden(viewModel.isSigningOut)
        .task(id: cloudReady) {
            guard cloudReady else { return }
            await viewModel.load(session: session)
        }
        .alert(L10n.text("account_management.sign_out.confirm.title"), isPresented: $showSignOutConfirm) {
            Button(L10n.text("settings.sign_out"), role: .destructive) {
                Task { await viewModel.signOut(session: session, notifyServer: !offline) }
            }
            Button(L10n.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(signOutExplanation)
        }
        .onChange(of: viewModel.otpCode) {
            viewModel.completeOTPIfReady()
        }
        .onChange(of: viewModel.identityReauthOTPCode) {
            viewModel.verifyIdentityReauthOTPIfReady()
        }
        .onChange(of: viewModel.identityTargetOTPCode) {
            viewModel.submitIdentityTargetOTPIfReady()
        }
    }

    private func accountInfoSection(_ profile: AccountProfile) -> some View {
        Section(L10n.ui("账号信息")) {
            NavigationLink {
                AccountDetails(profile: profile)
            } label: {
                SettingRow(icon: "person", title: L10n.ui("昵称"),
                           detail: profile.displayName.isEmpty ? "—" : profile.displayName)
                    .lineLimit(1).truncationMode(.middle)
            }.accessibilityIdentifier("settings.profile")
            Button {
                UIPasteboard.general.string = String(profile.accountID)
                copied = true
            } label: {
                HStack {
                    SettingRow(icon: "person.text.rectangle", title: L10n.ui("账号 ID"), detail: String(profile.accountID))
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.ui("复制账号 ID"))
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
    }

    private func identitySection(_ identities: AccountIdentityList) -> some View {
        Section {
            ForEach(identities.identities.sorted { $0.provider == .apple && $1.provider != .apple }, id: \.provider) { status in
                AccountIdentityRow(
                    status: status,
                    onBind: { viewModel.beginBind(status.provider) },
                    onChange: { viewModel.beginChange(status.provider) }
                )
            }
        } header: {
            Text(L10n.text("account_management.identity.section.title"))
        } footer: {
            if viewModel.profile?.contact.lowercased().hasSuffix("@privaterelay.appleid.com") == true {
                Text(L10n.ui("Apple 隐私邮箱与邮箱登录分开管理。"))
            }
        }
    }

    @ViewBuilder private var dangerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("account_management.deactivation.intro"))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    showAdvancedOptions.toggle()
                }
            } label: {
                HStack {
                    Text(
                        showAdvancedOptions
                            ? L10n.text("account_management.advanced.hide")
                            : L10n.text("account_management.advanced.show")
                    )
                    Image(systemName: showAdvancedOptions ? "chevron.up" : "chevron.down")
                }
                .font(.footnote.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(SettingsTheme.accent)

            if showAdvancedOptions {
                VStack(spacing: 12) {
                    Toggle(L10n.text("account_management.deactivation.immediate"), isOn: $viewModel.options.immediateDeactivation)
                    if viewModel.options.immediateDeactivation == false {
                        Stepper(value: $viewModel.options.countdownHours, in: 1...168) {
                            HStack {
                                Text(L10n.text("account_management.deactivation.countdown_label"))
                                Spacer()
                                Text(
                                    String(
                                        format: L10n.text("account_management.deactivation.countdown_hours"),
                                        locale: Locale.current,
                                        viewModel.options.countdownHours
                                    )
                                )
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Toggle(L10n.text("account_management.deactivation.anonymize"), isOn: $viewModel.options.anonymizePersonalData)
                    Toggle(L10n.text("account_management.deactivation.delete_related"), isOn: $viewModel.options.deleteRelatedData)
                    Stepper(value: $viewModel.options.dataRetentionDays, in: 0...365) {
                        HStack {
                            Text(L10n.text("account_management.deactivation.retention_label"))
                            Spacer()
                            Text(
                                String(
                                    format: L10n.text(viewModel.options.dataRetentionDays == 1 ? "account_management.deactivation.retention_day" : "account_management.deactivation.retention_days"),
                                    locale: Locale.current,
                                    viewModel.options.dataRetentionDays
                                )
                            )
                            .foregroundStyle(.secondary)
                        }
                    }
                    TextField(L10n.text("account_management.deactivation.reason_placeholder"), text: $viewModel.options.reason)
                        .textFieldStyle(.roundedBorder)
                }
                .font(.subheadline)
            }
        }
        .padding(.vertical, 8)

        Button(role: .destructive) {
            viewModel.beginDeactivation()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "trash").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("account_management.deactivation.request_title"))
                        .font(.body.weight(.semibold))
                    Text(L10n.text("account_management.deactivation.request_subtitle"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var deactivationOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture {
                    if case .chooseVerification = viewModel.flowState {
                        viewModel.cancelFlow()
                    }
                }

            switch viewModel.flowState {
            case .chooseVerification:
                VerificationMethodCard(
                    isSending: viewModel.isRequestingDeactivationOTP,
                    channels: viewModel.availableVerificationChannels,
                    maskedTarget: { viewModel.maskedTarget(for: $0) },
                    onSelect: { channel in
                        Task { await viewModel.requestVerification(channel) }
                    },
                    onCancel: viewModel.cancelFlow
                )
            case .enteringOTP(let channel, _):
                OTPVerificationCard(
                    title: L10n.text("account_management.deactivation.otp.title"),
                    subtitle: L10n.text("account_management.deactivation.otp.subtitle"),
                    target: viewModel.maskedTarget(for: channel),
                    isSendingCode: viewModel.isRequestingDeactivationOTP,
                    errorMessage: viewModel.otpError,
                    code: $viewModel.otpCode,
                    countdown: viewModel.resendCountdown,
                    onBack: {
                        viewModel.beginDeactivation()
                    },
                    onResend: {
                        Task { await viewModel.requestVerification(channel) }
                    }
                )
            case .appleReauth:
                AppleReauthCard(
                    onCancel: viewModel.cancelFlow,
                    onCompletion: handleDeactivationAppleReauthResult
                )
            case .finalConfirmation:
                FinalDeleteConfirmationDialog(
                    phrase: viewModel.requiredConfirmationPhrase,
                    onCancel: viewModel.cancelFlow,
                    onConfirm: {
                        Task { await viewModel.submitFinalDeactivation() }
                    }
                )
            case .submitting:
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.text("account_management.deactivation.submitting"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .failed(let message):
                AccountFailureCard(message: message, onBack: viewModel.beginDeactivation, onCancel: viewModel.cancelFlow)
            case .idle, .completed:
                EmptyView()
            }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.2), value: viewModel.flowState)
    }

    @ViewBuilder
    private var identityOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture {
                    if case .choosingReauth = viewModel.identityFlowState {
                        viewModel.cancelIdentityFlow()
                    }
                }

            switch viewModel.identityFlowState {
            case .choosingReauth:
                VerificationMethodCard(
                    title: L10n.text("account_management.verify.security_title"),
                    message: L10n.text("account_management.identity.reauth.message"),
                    errorMessage: viewModel.otpError,
                    channels: viewModel.availableIdentityVerificationChannels,
                    maskedTarget: { viewModel.maskedTarget(for: $0) },
                    onSelect: { channel in
                        Task { await viewModel.requestIdentityReauth(channel) }
                    },
                    onCancel: viewModel.cancelIdentityFlow
                )
            case .reauthOTP(_, let channel, let otpID):
                OTPVerificationCard(
                    title: L10n.text("account_management.identity.reauth.otp.title"),
                    subtitle: L10n.text("account_management.identity.reauth.otp.subtitle"),
                    target: viewModel.maskedTarget(for: channel),
                    hasSentCode: otpID != nil,
                    isSendingCode: viewModel.isRequestingIdentityReauthOTP,
                    isVerifying: viewModel.isVerifyingOTP,
                    errorMessage: viewModel.otpError,
                    code: $viewModel.identityReauthOTPCode,
                    countdown: viewModel.identityResendCountdown,
                    onBack: {
                        viewModel.restartIdentityFlow()
                    },
                    onResend: {
                        Task { await viewModel.requestIdentityReauthOTP(channel) }
                    }
                )
            case .reauthApple:
                AppleReauthCard(
                    onCancel: viewModel.handleIdentityAppleReauthCancelled,
                    onCompletion: handleIdentityAppleReauthResult
                )
            case .enteringTarget(let operation, _):
                if case .bind(.apple) = operation {
                    AppleReauthCard(
                        title: L10n.text("account_management.identity.target.apple.bind_title"),
                        message: L10n.text("account_management.identity.target.apple.subtitle"),
                        onCancel: viewModel.handleIdentityAppleBindCancelled,
                        onCompletion: handleIdentityAppleBindResult
                    )
                } else {
                    IdentityTargetInputCard(
                        provider: operation.targetProvider,
                        isChange: {
                            if case .change = operation { return true }
                            return false
                        }(),
                        target: $viewModel.identityTargetInput,
                        phoneInput: $viewModel.identityTargetPhoneInput,
                        emailInput: $viewModel.identityTargetEmailInput,
                        isPhoneLocked: viewModel.lockedIdentityTargetPhone != nil,
                        isEmailLocked: viewModel.lockedIdentityTargetEmail != nil,
                        canSendOTP: viewModel.canRequestIdentityTargetOTP,
                        isSendingOTP: viewModel.isRequestingIdentityTargetOTP,
                        errorMessage: viewModel.otpError,
                        onBack: viewModel.restartIdentityFlow,
                        onSendOTP: {
                            Task { await viewModel.requestTargetOTP() }
                        }
                    )
                    .onChange(of: viewModel.identityTargetPhoneInput.rawInput) { viewModel.clearTargetIssue() }
                    .onChange(of: viewModel.identityTargetEmailInput.normalizedEmail) { viewModel.clearTargetIssue() }
                }
            case .targetOTP(let operation, _, _, _):
                OTPVerificationCard(
                    title: L10n.text("account_management.identity.target.otp.title"),
                    subtitle: L10n.text("account_management.identity.target.otp.subtitle"),
                    target: viewModel.identityTargetOTPDisplayValue,
                    footerHint: operation.targetProvider == .phone
                        ? L10n.text(
                            "account_management.identity.phone.change_to_edit",
                            fallback: "如需修改手机号，请返回上一步"
                        )
                        : operation.targetProvider == .email
                            ? L10n.text(
                                "account_management.identity.email.change_to_edit",
                                fallback: "如需修改邮箱，请返回上一步"
                            )
                            : nil,
                    isSendingCode: viewModel.isRequestingIdentityTargetOTP,
                    isVerifying: viewModel.isVerifyingOTP,
                    errorMessage: viewModel.otpError,
                    code: $viewModel.identityTargetOTPCode,
                    countdown: viewModel.identityResendCountdown,
                    onBack: viewModel.backToIdentityTargetInput,
                    onResend: {
                        Task { await viewModel.requestTargetOTP() }
                    }
                )
            case .submitting:
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.text("account_management.identity.submitting"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .completed(let operation):
                IdentityOperationResultCard(operation: operation, onDismiss: viewModel.dismissIdentityCompletion)
            case .failed(let message):
                AccountFailureCard(
                    message: message,
                    onBack: viewModel.restartIdentityFlow,
                    onCancel: viewModel.cancelIdentityFlow
                )
            case .idle:
                EmptyView()
            }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.2), value: viewModel.identityFlowState)
    }

    private func handleDeactivationAppleReauthResult(_ result: Result<ASAuthorization, Error>) {
        do {
            let authorization = try result.get()
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8),
                  identityToken.isEmpty == false
            else {
                throw AccountManagementError.invalidAppleCredential
            }
            let authorizationCode = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            viewModel.completeAppleReauth(
                identityToken: identityToken,
                authorizationCode: authorizationCode,
                userIdentifier: credential.user
            )
        } catch {
            viewModel.failAppleReauth(error)
        }
    }

    private func handleIdentityAppleReauthResult(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            do {
                let credential = try appleCredential(from: authorization)
                viewModel.completeIdentityAppleReauth(
                    identityToken: credential.identityToken,
                    authorizationCode: credential.authorizationCode,
                    userIdentifier: credential.userIdentifier
                )
            } catch {
                if AuthUserFacingErrorMapper.isAppleSignInCancelled(error) {
                    viewModel.handleIdentityAppleReauthCancelled()
                } else {
                    viewModel.failIdentityFlow(error.localizedDescription)
                }
            }
        case .failure(let error):
            if AuthUserFacingErrorMapper.isAppleSignInCancelled(error) {
                viewModel.handleIdentityAppleReauthCancelled()
            } else {
                viewModel.failIdentityFlow(error.localizedDescription)
            }
        }
    }

    private func handleIdentityAppleBindResult(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            do {
                let credential = try appleCredential(from: authorization)
                viewModel.completeIdentityAppleBind(
                    identityToken: credential.identityToken,
                    authorizationCode: credential.authorizationCode,
                    userIdentifier: credential.userIdentifier
                )
            } catch {
                if AuthUserFacingErrorMapper.isAppleSignInCancelled(error) {
                    viewModel.handleIdentityAppleBindCancelled()
                } else {
                    viewModel.failIdentityFlow(error.localizedDescription)
                }
            }
        case .failure(let error):
            if AuthUserFacingErrorMapper.isAppleSignInCancelled(error) {
                viewModel.handleIdentityAppleBindCancelled()
            } else {
                viewModel.failIdentityFlow(error.localizedDescription)
            }
        }
    }

    private func appleCredential(from authorization: ASAuthorization) throws -> (
        identityToken: String,
        authorizationCode: String?,
        userIdentifier: String
    ) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8),
              identityToken.isEmpty == false
        else {
            throw AccountManagementError.invalidAppleCredential
        }
        let authorizationCode = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        return (identityToken, authorizationCode, credential.user)
    }
}
