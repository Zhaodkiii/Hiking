import Combine
import Foundation

@MainActor
struct AppContentDependencies {
    let notificationStore: NotificationStore
    let notificationClient: any NotificationClient
    let routeCoordinator: RouteCoordinator
    let notificationDeliveryCoordinator: NotificationDeliveryCoordinator
    let coordinator: AppCoordinatorDependencies
}

@MainActor
struct AppCoordinatorDependencies {
    let sessionStore: AppSessionStore
    let lifecycle: AppLifecycleCoordinator
    let authRepository: AuthRepository
    let accountManagementRepository: AccountManagementRepository
    let makeLoginViewModel: () -> LoginViewModel
    let makeDestinationAPI: (Int64?) -> DestinationAPI
    let makeHikingOSSContext: (Int64) -> HikingOSSContext?
    let makeAccountManagementViewModel: () -> AccountManagementViewModel
    let notificationStore: NotificationStore
}

@MainActor
final class AppContainer {
    let environment: SupportAppEnvironment
    let backend: SupportBackend
    let contentDependencies: AppContentDependencies
    let ossConfigurationStore: SupportOSSConfigurationStore
    let fileCacheManager: FileCacheManager
    let fileTransferService: FileTransferService
    let accountSessionRuntime: AccountSessionRuntime

    private let logger: ConsoleLogger

    private init(
        environment: SupportAppEnvironment,
        backend: SupportBackend,
        contentDependencies: AppContentDependencies,
        ossConfigurationStore: SupportOSSConfigurationStore,
        fileCacheManager: FileCacheManager,
        fileTransferService: FileTransferService,
        accountSessionRuntime: AccountSessionRuntime,
        logger: ConsoleLogger
    ) {
        self.environment = environment
        self.backend = backend
        self.contentDependencies = contentDependencies
        self.ossConfigurationStore = ossConfigurationStore
        self.fileCacheManager = fileCacheManager
        self.fileTransferService = fileTransferService
        self.accountSessionRuntime = accountSessionRuntime
        self.logger = logger
    }

    static func live() -> AppContainer {
        let app = live(environment: SupportAppEnvironment.current, notificationCore: NotificationAssembly.live)
        NoticeHub.shared.app = app
        return app
    }

    static func live(environment: SupportAppEnvironment, notificationCore: NotificationAssemblyProduct? = nil) -> AppContainer {
        SupportLogger.configure(level: environment.logLevel, subsystem: environment.subsystem)
        let logger = ConsoleLogger()
        logger.info("AppContainer 开始组合各领域 Assembly", module: .app)

        let backend = SupportBackend(baseURL: environment.apiBaseURL, logger: logger)

        let infrastructure = AppAssembly.makeInfrastructure(
            environment: environment,
            backend: backend,
            logger: logger
        )
        let auth = AuthAssembly.makeCore(backend: backend, logger: logger)
        let notification = notificationCore ?? NotificationAssembly.makeCore(logger: logger)

        let tokenProvider = backend.tokenProvider()
        let sessionStore = AppSessionStore(
            snapshotStore: auth.sessionSnapshotStore,
            tokenProvider: tokenProvider,
            logger: logger
        )
        sessionStore.bindRestoreSessionUseCase(auth.restoreSessionUseCase)

        logger.info("AppAssembly 装配启动协调器", module: .app)
        let bootstrapper = AppBootstrapper(logger: logger)

        let accountSessionRuntime = AccountSessionRuntime(
            routeCoordinator: notification.routeCoordinator,
            storageRegistry: infrastructure.storageRegistry,
            logger: logger
        )
        let lifecycle = AppLifecycleCoordinator(
            sessionStore: sessionStore,
            appBootstrapper: bootstrapper,
            deviceRegistration: auth.deviceRegistrationCoordinator,
            accountSessionRuntime: accountSessionRuntime,
            logger: logger
        )
        notification.routeCoordinator.bind(lifecycle: lifecycle)

        let container = AppContainer(
            environment: environment,
            backend: backend,
            contentDependencies: AppContentDependencies(
                notificationStore: notification.notificationStore,
                notificationClient: notification.notificationClient,
                routeCoordinator: notification.routeCoordinator,
                notificationDeliveryCoordinator: notification.notificationDeliveryCoordinator,
                coordinator: AppCoordinatorDependencies(
                    sessionStore: sessionStore,
                    lifecycle: lifecycle,
                    authRepository: auth.authRepository,
                    accountManagementRepository: auth.accountManagementRepository,
                    makeLoginViewModel: {
                        LoginViewModel(
                            signInWithAppleUseCase: SignInWithAppleUseCase(authRepository: auth.authRepository),
                            signInWithDeviceUseCase: SignInWithDeviceUseCase(authRepository: auth.authRepository),
                            requestPhoneOTPUseCase: RequestPhoneOTPUseCase(authRepository: auth.authRepository),
                            signInWithPhoneOTPUseCase: SignInWithPhoneOTPUseCase(authRepository: auth.authRepository),
                            repository: auth.authRepository,
                            sessionStore: sessionStore,
                            notificationClient: notification.notificationClient,
                            accountSwitchHandler: accountSessionRuntime
                        )
                    },
                    makeDestinationAPI: { accountID in
                        DestinationAPI(baseURL: backend.baseURL, accountID: accountID, tokens: tokenProvider) {
                            guard let accountID else { return true }
                            guard case let .signedIn(active) = sessionStore.state else { return false }
                            return lifecycle.canUseCloud && active.accountID == accountID
                        }
                    },
                    makeHikingOSSContext: { accountID in
                        let api = HikingOSSBackend(baseURL: backend.baseURL, accountID: accountID, tokens: tokenProvider)
                        let sourceAccount: () throws -> Int64 = {
                            guard lifecycle.canUseCloud, case let .signedIn(activeSession) = sessionStore.state,
                                  activeSession.accountID == accountID else {
                                throw HikingOSSFileError.accountChanged
                            }
                            return activeSession.accountID
                        }
                        let files = HikingOSSFiles(api: api, sourceAccount: { try sourceAccount() })
                        return HikingOSSContext(accountID: accountID, files: files, api: api, sourceAccount: sourceAccount)
                    },
                    makeAccountManagementViewModel: {
                        AccountManagementViewModel(
                            loadAccountProfileUseCase: LoadAccountProfileUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            loadAccountIdentitiesUseCase: LoadAccountIdentitiesUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            requestAccountVerificationUseCase: RequestAccountVerificationUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            requestIdentityVerificationUseCase: RequestIdentityVerificationUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            verifyIdentityVerificationUseCase: VerifyIdentityVerificationUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            bindAccountIdentityUseCase: BindAccountIdentityUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            changeAccountIdentityUseCase: ChangeAccountIdentityUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            submitAccountDeactivationUseCase: SubmitAccountDeactivationUseCase(
                                repository: auth.accountManagementRepository
                            ),
                            accountManagementRepository: auth.accountManagementRepository,
                            signOutUseCase: auth.signOutUseCase,
                            sessionStore: sessionStore
                        )
                    },
                    notificationStore: notification.notificationStore
                )
            ),
            ossConfigurationStore: infrastructure.ossConfigurationStore,
            fileCacheManager: infrastructure.fileCacheManager,
            fileTransferService: infrastructure.fileTransferService,
            accountSessionRuntime: accountSessionRuntime,
            logger: logger
        )
        logger.info("AppContainer 组合完成：容器仅持有 Assembly facade 与共享运行时", module: .app)
        return container
    }
}
