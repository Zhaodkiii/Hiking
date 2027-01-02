import Combine
import Foundation

enum CloudAuthorization: Equatable {
    case pending, checking, verified, retrying, requiresLogin
}

@MainActor
final class AppLifecycleCoordinator: ObservableObject {
    @Published private(set) var sessionState: AppSessionState = .loading
    @Published private(set) var preparedAccountID: Int64?
    @Published private(set) var authorization: CloudAuthorization = .pending
    @Published private(set) var invalidationMessage: String?

    var canUseCloud: Bool {
        guard case .signedIn(let session) = sessionState else { return false }
        return authorization == .verified && preparedAccountID == session.accountID
    }

    private let sessionStore: AppSessionStore
    private let appBootstrapper: AppBootstrapper
    private let deviceRegistration: DeviceRegistrationCoordinator
    private let accountSessionRuntime: AccountSessionRuntime
    private let logger: Logger
    private var cancellables = Set<AnyCancellable>()
    private var runtimeTask: Task<Void, Never>?
    private var validationTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var signingOut = false
    private var online = false
    private var active = true
    private var failureCount = 0
    private var validationWindow = RefreshWindow(seconds: 300)

    init(
        sessionStore: AppSessionStore,
        appBootstrapper: AppBootstrapper,
        deviceRegistration: DeviceRegistrationCoordinator,
        accountSessionRuntime: AccountSessionRuntime,
        logger: Logger
    ) {
        self.sessionStore = sessionStore
        self.appBootstrapper = appBootstrapper
        self.deviceRegistration = deviceRegistration
        self.accountSessionRuntime = accountSessionRuntime
        self.logger = logger

        sessionStore.$isSigningOut.removeDuplicates()
            .sink { [weak self] signingOut in
                guard let self else { return }
                self.signingOut = signingOut
                if signingOut {
                    self.stopValidation()
                    self.authorization = .pending
                } else {
                    self.startValidation()
                }
            }
            .store(in: &cancellables)
        sessionStore.$state.removeDuplicates()
            .sink { [weak self] state in self?.transition(to: state) }
            .store(in: &cancellables)
    }

    func bootstrapLaunchAfterNetworkEvaluation(networkHasEvaluated: Bool, networkSatisfied: Bool) async {
        active = true
        online = networkHasEvaluated && networkSatisfied
        if !online {
            stopValidation()
            if authorization != .requiresLogin { authorization = .pending }
        }
        await sessionStore.restoreIfNeeded()
        guard !Task.isCancelled else { return }
        // A short background visit must not restart the five-minute interval.
        let remaining = validationWindow.remaining()
        if canUseCloud, remaining > 0 {
            if timer == nil, validationTask == nil { scheduleValidation(after: remaining) }
            return
        }
        startValidation()
    }

    /// A user retry can skip the backoff, but shares any validation already in flight.
    func retryCloudValidation() async {
        guard !canUseCloud, case .signedIn = sessionState else { return }
        startValidation()
        await validationTask?.value
    }

    func suspendValidation() {
        active = false
        stopValidation(preservingSuccess: true)
    }

    func dismissInvalidationMessage() {
        invalidationMessage = nil
    }

    func handleSignedOutTask() async {
        guard case .signedOut = sessionState else { return }
        await runtimeTask?.value
    }

    func handleServerAuthInvalidationIfNeeded(generation: UUID, code: Int?, message: String) async {
        guard await sessionStore.invalidate(generation: generation) else { return }
        showReauthentication(code: code, message: message)
    }

    private func showReauthentication(code: Int?, message: String) {
        guard case .signedOut = sessionState else { return }
        authorization = .requiresLogin
        invalidationMessage = Self.reauthenticationMessage(code: code, message: message)
    }

    static func reauthenticationMessage(code: Int?, message: String) -> String {
        if code == 40105 || message == "device_session_replaced" {
            return L10n.ui("此账号已在其他设备登录。如果不是你本人操作，请检查账号安全。")
        }
        if code == 40103 || message == "user_inactive" {
            return L10n.ui("此账号暂不可用，请联系支持人员。")
        }
        return L10n.ui("登录已失效，请重新登录原账号后继续同步。")
    }

    private func transition(to state: AppSessionState) {
        let previous = sessionState
        sessionState = state
        guard previous != state else { return }
        // A refreshed profile is not an account switch.
        if case .signedIn(let old) = previous, case .signedIn(let new) = state,
           old.accountID == new.accountID, old.signedInAt == new.signedInAt { return }

        stopValidation()
        authorization = .pending
        invalidationMessage = nil
        preparedAccountID = nil
        deviceRegistration.reset()
        if case .signedOut = state {
            deviceRegistration.clearAuthenticatedDeviceState()
        }
        logger.info("会话身份切换 state=\(state.logValue)", module: .lifecycle)

        // Keep cache namespace switches ordered. Remote requests never delay local identity.
        let prior = runtimeTask
        runtimeTask = Task { [accountSessionRuntime, appBootstrapper] in
            await prior?.value
            await appBootstrapper.resetLaunchBootstrap()
            switch state {
            case .signedIn(let session):
                await accountSessionRuntime.activateUser(accountID: session.accountID)
            case .signedOut:
                await accountSessionRuntime.activateGuest()
            case .loading:
                break
            }
        }
        startValidation()
    }

    private func stopValidation(preservingSuccess: Bool = false) {
        if !preservingSuccess { validationWindow.invalidate() }
        timer?.cancel()
        timer = nil
        validationTask?.cancel()
        validationTask = nil
        failureCount = 0
    }

    private func startValidation() {
        guard !signingOut, online, active, validationTask == nil, sessionState != .loading else { return }
        timer?.cancel()
        timer = nil
        validationWindow.invalidate()
        validationTask = Task { [weak self] in
            guard let self else { return }
            await self.runtimeTask?.value
            guard !Task.isCancelled else { return }
            await self.appBootstrapper.bootstrapAppLaunchIfNeeded()
            guard !Task.isCancelled else { return }

            switch self.sessionState {
            case .signedIn:
                await self.validateAndPrepare()
            case .signedOut:
                await self.deviceRegistration.registerGuestDevice(reason: .guestColdLaunch)
            case .loading:
                break
            }
            if !Task.isCancelled { self.validationTask = nil }
        }
    }

    private func validateAndPrepare() async {
        if !canUseCloud { authorization = .checking }
        let result = await sessionStore.validate()
        guard !Task.isCancelled else { return }
        switch result {
        case .verified(let session):
            if preparedAccountID != session.accountID {
                guard let owner = await sessionStore.registrationOwner(for: session.accountID) else {
                    if !Task.isCancelled { retryLater() }
                    return
                }
                let outcome = await deviceRegistration.requestRegisterWithLimitedRetry(
                    reason: .signedInColdLaunch, session: session
                )
                guard !Task.isCancelled else { return }
                switch outcome {
                case .authSessionInvalidated:
                    let reason = deviceRegistration.rejection
                    if await sessionStore.rejectRegistration(owner) {
                        showReauthentication(code: reason?.code, message: reason?.message ?? "")
                    } else if !Task.isCancelled {
                        // Another validation replaced the snapshot. Check that login anew.
                        deviceRegistration.reset()
                        retryLater()
                    }
                    return
                case .failedRetryable:
                    retryLater()
                    return
                case .submitted, .skippedSameLaunchSubmission: break
                }
                guard !Task.isCancelled else { return }
                preparedAccountID = session.accountID
            }
            authorization = .verified
            failureCount = 0
            validationWindow.recordSuccess()
            scheduleValidation(after: validationWindow.remaining())
        case .retry:
            retryLater()
        case .superseded:
            // A concurrent snapshot write can supersede validation without changing the account.
            if case .signedIn = sessionState { retryLater() }
        case .rejected(let code, let message):
            sessionStore.setSignedOut()
            showReauthentication(code: code, message: message)
        }
    }

    private func retryLater() {
        if !canUseCloud { authorization = .retrying }
        let delays: [TimeInterval] = [3, 10, 30, 60, 120, 300]
        scheduleValidation(after: delays[min(failureCount, delays.count - 1)])
        failureCount += 1
    }

    private func scheduleValidation(after seconds: TimeInterval) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.startValidation()
        }
    }
}

extension AppSessionState {
    var logValue: String {
        switch self {
        case .loading: return "loading"
        case .signedOut: return "signedOut"
        case .signedIn(let session): return "signedIn(\(session.accountID))"
        }
    }
}
