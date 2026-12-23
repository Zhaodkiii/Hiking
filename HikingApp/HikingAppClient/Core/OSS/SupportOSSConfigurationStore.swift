import Foundation

enum SupportOSSConfigurationError: Error {
    /// STS 返回缺少 bucket/region/endpoint 或 AccessKey
    case incompleteSTSResponse
}

/// 既有下载链路按需取证，直传只使用服务端签发的单对象 PUT。
@MainActor
final class SupportOSSConfigurationStore {
    private(set) var snapshot: AliyunOSSRuntimeConfig?

    private let logger: Logger
    private var generation = UUID()

    init(logger: Logger = ConsoleLogger()) {
        self.logger = logger
    }

    func clear() {
        generation = UUID()
        snapshot = nil
        logger.debug("OSS STS 缓存已清理", module: .oss)
    }

    /// 无缓存或临近过期再刷新。
    func configurationForDownload(using api: SupportOSSAPI) async throws -> AliyunOSSRuntimeConfig {
        if let s = snapshot, s.isFresh(thresholdSeconds: 300) {
            logger.debug(
                "OSS STS 缓存命中 bucket=\(s.bucketName) region=\(s.region)",
                module: .oss
            )
            return s
        }
        let owner = generation
        let response = try await api.getSTSCredentials()
        guard !Task.isCancelled, owner == generation else { throw CancellationError() }
        guard let cfg = AliyunOSSRuntimeConfig(response: response) else {
            throw SupportOSSConfigurationError.incompleteSTSResponse
        }
        snapshot = cfg
        logger.info(
            "OSS 配置已刷新 bucket=\(cfg.bucketName) region=\(cfg.region)",
            module: .oss
        )
        return cfg
    }
}
