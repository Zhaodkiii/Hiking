import AuthenticationServices
import SwiftUI
import UIKit

struct LoginView: View {
    enum PresentationMode {
        case primarySignIn
        case upgradeDeviceAccount
    }

    @ObservedObject var viewModel: LoginViewModel
    var mode: PresentationMode = .primarySignIn

    @Environment(\.webAuthenticationSession) private var browser
    private let market = LoginMarket(country: SparkSystemInfo.shared.mostLikelyCountryCode)
    @State private var showCodeLogin = false
    @Environment(\.colorScheme) private var scheme
    @State private var hasAgreedToLegal = false
    @State private var legalAgreementShakeTrigger = 0
    @State private var showsLegalValidationHighlight = false
    @State private var showsInitialLegalPrompt = false
    @AppStorage("auth.login.initial_legal_prompt_accepted") private var hasAcceptedInitialLegalPrompt = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Image("LoginDawn").resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: min(540, proxy.size.height * (market.google ? 0.40 : 0.51)))
                        .clipped()
                        .mask(LinearGradient(stops: [
                            .init(color: .black, location: 0.72),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.appName).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text(L10n.text("auth.login.subtitle")).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                    .padding(.horizontal, 26)

                    Spacer(minLength: 24)
                    actionButtons.frame(maxWidth: 420).padding(.horizontal, 22)
                    Spacer(minLength: 12)
                    LoginLegalAgreementNote(
                        hasAgreed: hasAgreedToLegal,
                        shakeTrigger: legalAgreementShakeTrigger,
                        showsValidationHighlight: showsLegalValidationHighlight,
                        onOpenAgreementPrompt: { presentInitialLegalPrompt() }
                    ).padding(.horizontal, 16).padding(.bottom, 8)
                }
                .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectHidden(true, for: .top)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(uiColor: .systemBackground))
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showCodeLogin) {
            if market.phone { PhoneLoginView(viewModel: viewModel) }
            else { EmailLoginView(viewModel: viewModel) }
        }
        .disabled(viewModel.isLoading)
        .interactiveDismissDisabled(viewModel.isLoading)
        .overlay {
            if viewModel.isLoading {
                ProgressView()
                    .scaleEffect(1.5)
            }
        }
        .sheet(isPresented: $showsInitialLegalPrompt) {
            initialLegalPromptSheet
        }
        .onChange(of: hasAgreedToLegal) { _, agreed in
            if agreed {
                showsLegalValidationHighlight = false
            }
        }
        .onAppear {
            if hasAcceptedInitialLegalPrompt {
                hasAgreedToLegal = true
            } else {
                presentInitialLegalPrompt(showsWarning: false)
            }
        }
    }

    private func requireLegalAgreementBeforeLogin() {
        presentInitialLegalPrompt()
    }

    private func presentInitialLegalPrompt(showsWarning: Bool = true) {
        if showsWarning {
            showsLegalValidationHighlight = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            legalAgreementShakeTrigger += 1
        }

        showsInitialLegalPrompt = true
    }

    @ViewBuilder
    private var initialLegalPromptSheet: some View {
        LoginInitialLegalPromptSheet(
            onDecline: {
                hasAcceptedInitialLegalPrompt = false
                hasAgreedToLegal = false
                showsInitialLegalPrompt = false
            },
            onAgree: {
                hasAcceptedInitialLegalPrompt = true
                hasAgreedToLegal = true
                showsLegalValidationHighlight = false
                showsInitialLegalPrompt = false
            }
        )
    }

    private var actionButtons: some View {
        VStack(spacing: 14) {
            ZStack {
                SignInWithAppleButton(
                    .signIn,
                    onRequest: { request in
                        viewModel.prepareAppleRequest(request)
                    },
                    onCompletion: { result in
                        Task {
                            await viewModel.signInWithApple(result: result)
                        }
                    }
                )
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(height: 54)
                .clipShape(Capsule())
                .frame(maxWidth: .infinity, alignment: .center)
                .opacity(hasAgreedToLegal ? 1 : 0.55)
                .allowsHitTesting(hasAgreedToLegal)

                if hasAgreedToLegal == false {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            requireLegalAgreementBeforeLogin()
                        }
                        .accessibilityLabel(L10n.text("auth.login.legal.must_agree_hint"))
                }
            }

            if market.google {
                Button {
                    guard hasAgreedToLegal else { requireLegalAgreementBeforeLogin(); return }
                    Task {
                        await viewModel.signInWithGoogle { try await GoogleLogin.authorize(using: browser) }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image("GoogleSignInMark").resizable().frame(width: 44, height: 44)
                            .frame(width: 26, height: 26).clipped().accessibilityHidden(true)
                        Text(L10n.text("auth.google.button")).font(.body.weight(.medium))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(.white, in: Capsule())
                    .overlay(Capsule().strokeBorder(.gray, lineWidth: 1))
                }.buttonStyle(.plain).accessibilityIdentifier("login.google")
            }

            Button {
                if hasAgreedToLegal { showCodeLogin = true }
                else { requireLegalAgreementBeforeLogin() }
            } label: {
                Label(L10n.text(market.phone ? "auth.login.phone_button" : "auth.email.title"),
                      systemImage: market.phone ? "iphone" : "envelope")
                    .font(.headline).foregroundStyle(Color.hikingPine)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color.hikingPine.opacity(0.08), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.hikingPine, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(market.phone ? "login.phone" : "login.email")

            if mode == .primarySignIn {
                Button {
                    if hasAgreedToLegal {
                        Task { await viewModel.signInWithDevice() }
                    } else {
                        requireLegalAgreementBeforeLogin()
                    }
                } label: {
                    Text(L10n.text("auth.login.guest_mode"))
                        .font(.subheadline.bold()).foregroundStyle(Color.hikingPine)
                        .frame(minHeight: 44)
                }
                .padding(.top, 4)
                .accessibilityHint(L10n.text("auth.login.guest_mode.accessibility_hint"))
            }
        }
    }
}

private struct LoginInitialLegalPromptSheet: View {
    let onDecline: () -> Void
    let onAgree: () -> Void

    var body: some View {
        AdaptiveSheetContainer(
            showConfirmButton: false,
            toolbarHeight: 0,
            contentVerticalPadding: 0,
            toolbarPlacement: .hidden,
            onCancel: onDecline
        ) {
            LoginInitialLegalPromptContent(
                onDecline: onDecline,
                onAgree: onAgree
            )
        }
    }
}

private struct LoginInitialLegalPromptContent: View {
    let onDecline: () -> Void
    let onAgree: () -> Void

    @State private var legalURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(L10n.text("auth.login.initial_prompt.title"))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .center)

                    legalIntro

                    Text(L10n.text("auth.login.initial_prompt.route_note"))
                        .font(.body.weight(.semibold))
                        .lineSpacing(6)
                        .foregroundStyle(.primary)

                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(permissionItems, id: \.self) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Circle()
                                    .fill(Color.secondary)
                                    .frame(width: 9, height: 9)
                                    .padding(.top, 8)

                                Text(item)
                                    .font(.body)
                                    .lineSpacing(5)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Text(L10n.text("auth.login.initial_prompt.permission_note"))
                        .font(.body)
                        .lineSpacing(6)
                        .foregroundStyle(.secondary)

                    Text(L10n.text("auth.login.initial_prompt.security_commitment"))
                        .font(.body.weight(.semibold))
                        .lineSpacing(6)
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 26)
                .padding(.top, 26)
                .padding(.bottom, 18)
            }

            HStack(spacing: 18) {
                Button(action: onDecline) {
                    Text(L10n.text("auth.login.initial_prompt.decline"))
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onAgree) {
                    Text(L10n.text("auth.login.initial_prompt.agree"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color(red: 0.04, green: 0.36, blue: 0.26))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
                .padding(.bottom, 24)
            .background(Color(uiColor: .systemBackground))
        }
        .background(Color(uiColor: .systemBackground))
        .sheet(item: Binding(
            get: { legalURL.map(IdentifiableURL.init(url:)) },
            set: { legalURL = $0?.url }
        )) { item in
            SafariWebViewSheet(url: item.url)
        }
    }

    private var legalIntro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: L10n.text("auth.login.initial_prompt.intro"), L10n.appName))
                .font(.body)
                .lineSpacing(6)
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Button {
                    legalURL = AppEnvironment.current.termsOfServiceURL
                } label: {
                    Text(L10n.text("auth.login.initial_prompt.terms_link"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.hikingPine)
                }
                .buttonStyle(.plain)

                Text(L10n.text("auth.login.initial_prompt.link_separator"))
                    .font(.body)
                    .foregroundStyle(.secondary)

                Button {
                    legalURL = AppEnvironment.current.privacyPolicyURL
                } label: {
                    Text(L10n.text("auth.login.initial_prompt.privacy_link"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.hikingPine)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var permissionItems: [String] {
        [
            L10n.text("auth.login.initial_prompt.permission.device"),
            L10n.text("auth.login.initial_prompt.permission.location"),
            L10n.text("auth.login.initial_prompt.permission.photos"),
            L10n.text("auth.login.initial_prompt.permission.microphone"),
            L10n.text("auth.login.initial_prompt.permission.logs")
        ]
    }
}
