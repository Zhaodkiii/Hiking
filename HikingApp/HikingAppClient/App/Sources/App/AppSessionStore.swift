import Foundation
import Combine
import UIKit

enum AppSessionState: Equatable, Sendable {
    case loading
    case signedOut
    case signedIn(UserSession)
}

@MainActor
final class AppSessionStore: ObservableObject {
    @Published private(set) var state: AppSessionState = .loading

    @Published private(set) var isSigningOut = false

    func beginSignOut() { isSigningOut = true }
    func cancelSignOut() { isSigningOut = false }

    private var restoreSessionUseCase: RestoreSessionUseCase?
    private let snapshotStore: SessionSnapshotStore
    private let tokenProvider: AuthTokenProvider
    private let logger: Logger
    private var restoreTask: Task<Void, Never>?

    init(
        snapshotStore: SessionSnapshotStore,
        tokenProvider: AuthTokenProvider,
        restoreSessionUseCase: RestoreSessionUseCase? = nil,
        logger: Logger = ConsoleLogger()
    ) {
        self.snapshotStore = snapshotStore
        self.tokenProvider = tokenProvider
        self.restoreSessionUseCase = restoreSessionUseCase
        self.logger = logger
    }

    /// 解决与 `DefaultAuthRepository` 的循环依赖：先构造 sessionStore，再注入 restore use case。
    func bindRestoreSessionUseCase(_ useCase: RestoreSessionUseCase) {
        restoreSessionUseCase = useCase
    }

    /// Local-only. Expired credentials can identify the local owner, never authorize requests.
    func restoreIfNeeded() async {
        // Before the first unlock a Keychain miss is not evidence that the user signed out.
        guard case .loading = state, UIApplication.shared.isProtectedDataAvailable else { return }
        if let restoreTask {
            await restoreTask.value
            return
        }
        let task = Task {
            let snapshot = await snapshotStore.load()
            let restored: AppSessionState
            if let snapshot, snapshot.accountID > 0,
               await tokenProvider.hasMatchingIdentity(for: snapshot.accountID) {
                restored = .signedIn(snapshot)
            } else {
                restored = .signedOut
            }
            guard case .loading = state else { return }
            state = restored
        }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    func validate() async -> SessionValidation {
        guard case .signedIn(let owner) = state, let restoreSessionUseCase else { return .superseded }
        let result = await restoreSessionUseCase.execute()
        guard !Task.isCancelled, state == .signedIn(owner) else { return .superseded }
        if case .verified(let latest) = result {
            guard latest.accountID == owner.accountID else { return .superseded }
            if latest != owner {
                // ISO-8601 snapshot encoding can round the local login time to whole seconds.
                // Keep the in-memory login identity stable when merging a profile refresh.
                state = .signedIn(UserSession(
                    accountID: owner.accountID, email: latest.email, displayName: latest.displayName,
                    signedInAt: owner.signedInAt, signInMethod: latest.signInMethod,
                    isPro: latest.isPro, isNewUser: latest.isNewUser, isDeviceAccount: latest.isDeviceAccount
                ))
            }
        }
        return result
    }

    /// 登录成功后仅切换 UI 状态。快照与 Keychain token 已由认证仓储写入。
    func setAuthenticated(_ session: UserSession) {
        state = .signedIn(session)
        isSigningOut = false
        logger.info(
            "AppSessionStore：设置已登录状态 accountID=\(session.accountID) isPro=\(session.isPro)",
            module: .auth
        )
        Task { await verifyPersistedSnapshotMatchesMemory(session, context: "setAuthenticated") }
    }

    struct RegistrationOwner {
        fileprivate let session: UserSession
        fileprivate let revision: UUID
        fileprivate let generation: UUID
    }

    func registrationOwner(for accountID: Int64) async -> RegistrationOwner? {
        guard !isSigningOut, case .signedIn(let user) = state, user.accountID == accountID else { return nil }
        let revision = await snapshotStore.revision
        let generation = await tokenProvider.sessionGeneration()
        guard !Task.isCancelled, !isSigningOut, state == .signedIn(user) else { return nil }
        return RegistrationOwner(session: user, revision: revision, generation: generation)
    }

    /// An explicit device rejection can arrive before system event routing starts.
    /// The networking layer may already have revoked these credentials. Never clear
    /// credentials or a snapshot written by a subsequent login.
    func rejectRegistration(_ owner: RegistrationOwner) async -> Bool {
        guard !isSigningOut, !Task.isCancelled, state == .signedIn(owner.session),
              await snapshotStore.clear(ifRevision: owner.revision) else { return false }
        _ = await tokenProvider.clearTokens(ifGeneration: owner.generation)
        guard !isSigningOut, state == .signedIn(owner.session) else { return false }
        setSignedOut()
        return true
    }

    /// Ignore a previous request's notification after a login (including same-account login).
    func invalidate(generation: UUID) async -> Bool {
        guard !isSigningOut, case .signedIn(let current) = state else { return false }
        let revision = await snapshotStore.revision
        guard await tokenProvider.clearTokens(ifGeneration: generation),
              await snapshotStore.clear(ifRevision: revision),
              !isSigningOut, state == .signedIn(current) else { return false }
        setSignedOut()
        return true
    }

    /// 仓储已清理 token/snapshot 后，仅切换内存 UI 为未登录。
    func setSignedOut() {
        NoticeHub.shared.logout()
        state = .signedOut
        isSigningOut = false
        logger.info("AppSessionStore：设置未登录状态", module: .auth)
    }

    /// 检测「内存 signedIn」与 SessionSnapshotStore 是否一致。
    private func verifyPersistedSnapshotMatchesMemory(_ session: UserSession, context: String) async {
        guard let persisted = await snapshotStore.load() else {
            logger.warning(
                "AppSessionStore：\(context) 后内存为 signedIn(accountID=\(session.accountID))，但 SessionSnapshotStore.load()=nil（快照缺失或解码失败）",
                module: .auth
            )
            return
        }
        guard persisted.accountID == session.accountID else {
            logger.warning(
                "AppSessionStore：\(context) 后内存 accountID=\(session.accountID) 与快照 accountID=\(persisted.accountID) 不一致",
                module: .auth
            )
            return
        }
        logger.debug(
            "AppSessionStore：\(context) 后内存与快照一致 accountID=\(session.accountID)",
            module: .auth
        )
    }
}
