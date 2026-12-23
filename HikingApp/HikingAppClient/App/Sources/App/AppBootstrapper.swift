import Foundation

actor AppBootstrapper {
    private let logger: Logger
    private var launched = false

    init(logger: Logger) {
        self.logger = logger
    }

    func resetLaunchBootstrap() {
        launched = false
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
}
