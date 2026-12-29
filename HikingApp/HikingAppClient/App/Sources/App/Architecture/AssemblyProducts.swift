import Foundation

/// App 级基础设施装配产物。
struct AppInfrastructureAssemblyProduct {
    let storageRegistry: StorageRegistry
    let fileCacheManager: FileCacheManager
    let ossConfigurationStore: SupportOSSConfigurationStore
    let fileTransferService: FileTransferService
}

/// 认证领域装配产物。
struct AuthAssemblyProduct {
    let sessionSnapshotStore: SessionSnapshotStore
    let authRepository: any AuthRepository
    let restoreSessionUseCase: RestoreSessionUseCase
    let accountManagementRepository: AccountManagementRepository
    let signOutUseCase: SignOutUseCase
    let deviceRegistrationCoordinator: DeviceRegistrationCoordinator
}


/// 通知领域装配产物。
struct NotificationAssemblyProduct {
    let routeCoordinator: RouteCoordinator
    let notificationStore: NotificationStore
    let notificationMetricsStore: NotificationMetricsStore
    let notificationInboxStore: NotificationInboxStore
    let notificationQueue: NotificationQueue
    let notificationDeliveryCoordinator: NotificationDeliveryCoordinator
    let publishNotificationUseCase: PublishNotificationUseCase
    let notificationClient: any NotificationClient
}

enum AppAssembly {
    static func makeInfrastructure(
        environment: SupportAppEnvironment,
        backend: SupportBackend,
        logger: Logger
    ) -> AppInfrastructureAssemblyProduct {
        logger.info("AppAssembly 装配基础设施", module: .app)

        let ossConfigurationStore = SupportOSSConfigurationStore(logger: logger)
        let ossManager = OSSManager.shared
        let ossClient = OSSClientWrapper(manager: ossManager)
        ossManager.credentialsProvider = { [weak ossConfigurationStore, backend] in
            guard let store = ossConfigurationStore else {
                throw SupportOSSConfigurationError.incompleteSTSResponse
            }
            let config = try await store.configurationForDownload(using: backend.oss)
            return OSSCredentials(
                accessKeyId: config.accessKeyId,
                accessKeySecret: config.accessKeySecret,
                securityToken: config.securityToken,
                expiration: config.credentialExpiresAt
            )
        }

        let fileCacheManager = FileCacheManager(logger: logger)
        let fileTransferService = FileTransferService(
            api: backend.files,
            ossAPI: backend.oss,
            ossClient: ossClient,
            ossRuntimeConfigurator: ossManager,
            ossConfigurationStore: ossConfigurationStore,
            cacheManager: fileCacheManager,
            logger: logger
        )


        let storageRegistry = StorageRegistry.live(
            fileCacheManager: fileCacheManager,
            fileTransferService: fileTransferService,
            logger: logger
        )

        return AppInfrastructureAssemblyProduct(
            storageRegistry: storageRegistry,
            fileCacheManager: fileCacheManager,
            ossConfigurationStore: ossConfigurationStore,
            fileTransferService: fileTransferService
        )
    }
}

enum AuthAssembly {
    static func makeCore(
        backend: SupportBackend,
        logger: Logger
    ) -> AuthAssemblyProduct {
        logger.info("AuthAssembly 装配认证核心", module: .app)
        let snapshotStore = SessionSnapshotStore(logger: logger)
        let authRepository = DefaultAuthRepository(
            backend: backend,
            snapshotStore: snapshotStore,
            logger: logger
        )
        return AuthAssemblyProduct(
            sessionSnapshotStore: snapshotStore,
            authRepository: authRepository,
            restoreSessionUseCase: RestoreSessionUseCase(authRepository: authRepository),
            accountManagementRepository: DefaultAccountManagementRepository(backend: backend),
            signOutUseCase: SignOutUseCase(authRepository: authRepository),
            deviceRegistrationCoordinator: DeviceRegistrationCoordinator(backend: backend, logger: logger)
        )
    }
}


enum NotificationAssembly {
    // System callbacks can arrive before the first SwiftUI view exists.
    @MainActor static let live = makeCore(logger: ConsoleLogger())

    static func makeCore(logger: Logger) -> NotificationAssemblyProduct {
        logger.info("NotificationAssembly 装配通知核心", module: .app)
        let notificationStore = NotificationStore()
        let notificationMetricsStore = NotificationMetricsStore()
        let notificationInboxStore = NotificationInboxStore()
        let notificationQueue = NotificationQueue(
            metricsStore: notificationMetricsStore,
            inboxStore: notificationInboxStore,
            logger: logger
        )
        let notificationDelivery = NotificationDeliveryCoordinator(
            queue: notificationQueue,
            store: notificationStore,
            inboxStore: notificationInboxStore,
            metricsStore: notificationMetricsStore
        )
        let publishNotificationUseCase = PublishNotificationUseCase(deliveryCoordinator: notificationDelivery)
        let notificationClient = DefaultNotificationClient(publishUseCase: publishNotificationUseCase)
        notificationDelivery.startIfNeeded()
        let routeCoordinator = RouteCoordinator(logger: logger)
        return NotificationAssemblyProduct(
            routeCoordinator: routeCoordinator,
            notificationStore: notificationStore,
            notificationMetricsStore: notificationMetricsStore,
            notificationInboxStore: notificationInboxStore,
            notificationQueue: notificationQueue,
            notificationDeliveryCoordinator: notificationDelivery,
            publishNotificationUseCase: publishNotificationUseCase,
            notificationClient: notificationClient
        )
    }
}
