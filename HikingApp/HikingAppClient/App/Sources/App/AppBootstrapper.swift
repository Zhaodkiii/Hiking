import Foundation

actor AppBootstrapper {
    private let ossConfigurationStore: SupportOSSConfigurationStore
    private let ossAPI: SupportOSSAPI
    private let logger: Logger
    private var launched = false
    private var bootstrappedAccountIDs = Set<Int64>()
    private var credentialPrefetch: Task<Void, Never>?

    init(
        ossConfigurationStore: SupportOSSConfigurationStore,
        ossAPI: SupportOSSAPI,
        logger: Logger
    ) {
        self.ossConfigurationStore = ossConfigurationStore
        self.ossAPI = ossAPI
        self.logger = logger
    }

    func resetLaunchBootstrap() {
        credentialPrefetch?.cancel()
        credentialPrefetch = nil
        launched = false
        bootstrappedAccountIDs.removeAll()
        logger.debug("AppBootstrapper：启动引导状态已重置", module: .lifecycle)
    }

    func bootstrapAppLaunchIfNeeded() async {
        guard !launched else {
            logger.debug("AppBootstrapper：应用级引导已完成，跳过", module: .lifecycle)
            return
        }
        launched = true
        logger.info("AppBootstrapper：应用级引导完成", module: .lifecycle)
    }

    /// The account is already verified and its device is registered. Uploads can
    /// fetch credentials on demand, so a slow STS service must not block messaging.
    func bootstrapAccountIfNeeded(accountID: Int64) {
        guard !Task.isCancelled, bootstrappedAccountIDs.insert(accountID).inserted else { return }
        credentialPrefetch?.cancel()
        credentialPrefetch = Task(priority: .utility) { [ossConfigurationStore, ossAPI] in
            guard !Task.isCancelled else { return }
            await ossConfigurationStore.prefetchFromBackend(
                using: ossAPI, ownerAccountID: accountID, phase: "bootstrapIfNeeded")
        }
    }
}
