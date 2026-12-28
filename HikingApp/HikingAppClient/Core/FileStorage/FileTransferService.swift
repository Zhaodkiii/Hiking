import Foundation

protocol OSSRuntimeConfiguring: AnyObject, Sendable {
    func updateConfiguration(endpoint: String, bucket: String, region: String)
    func resetRuntimeCredentials()
}

extension OSSManager: OSSRuntimeConfiguring {}

final class NoopOSSRuntimeConfigurator: OSSRuntimeConfiguring {
    func updateConfiguration(endpoint: String, bucket: String, region: String) {}
    func resetRuntimeCredentials() {}
}

enum SupportFileTransferError: LocalizedError {
    case invalidDownloadURL
    case md5Mismatch
    case emptyObjectKey

    var errorDescription: String? {
        switch self {
        case .invalidDownloadURL:
            return L10n.ui("附件直链无效，无法下载")
        case .md5Mismatch:
            return L10n.ui("下载文件校验失败")
        case .emptyObjectKey:
            return L10n.ui("objectKey 为空，无法生成下载链接")
        }
    }
}

/// 仅用于既有附件的下载、缓存和业务关联。新增资源统一使用 HikingDirectUpload。
actor FileTransferService {
    private let api: SupportFileAPI
    private let ossAPI: SupportOSSAPI
    private let ossClient: OSSClientWrapper
    private let ossRuntimeConfigurator: any OSSRuntimeConfiguring
    private let ossConfigurationStore: SupportOSSConfigurationStore
    private let cacheManager: FileCacheManager
    private let logger: Logger

    init(
        api: SupportFileAPI,
        ossAPI: SupportOSSAPI,
        ossClient: OSSClientWrapper,
        ossRuntimeConfigurator: any OSSRuntimeConfiguring,
        ossConfigurationStore: SupportOSSConfigurationStore,
        cacheManager: FileCacheManager,
        logger: Logger = ConsoleLogger()
    ) {
        self.api = api
        self.ossAPI = ossAPI
        self.ossClient = ossClient
        self.ossRuntimeConfigurator = ossRuntimeConfigurator
        self.ossConfigurationStore = ossConfigurationStore
        self.cacheManager = cacheManager
        self.logger = logger
    }

    /// 账号切换/登出时统一清理 STS 与运行时 OSS client，防止跨账号复用旧临时凭证。
    func resetRuntimeCredentials() async {
        await MainActor.run {
            ossConfigurationStore.clear()
            ossRuntimeConfigurator.resetRuntimeCredentials()
        }
        logger.info("文件传输运行时凭证已清理", module: .oss)
    }

    func publicHTTPSURLForObjectKey(_ objectKey: String?) async -> URL? {
        let trimmed = objectKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmed.isEmpty == false else { return nil }
        do {
            let cfg = try await ossConfigurationStore.configurationForDownload(using: ossAPI)
            return Self.makePublicObjectURL(endpoint: cfg.endpointURL, bucket: cfg.bucketName, objectKey: trimmed)
        } catch {
            logger.debug("无法拼接 OSS 公网 URL：\(error.localizedDescription)", module: .cache)
            return nil
        }
    }

    func download(file: ManagedFileRecord) async throws -> URL {
        try await cacheManager.resolve(file) { [self] in
            let direct = file.filePath.flatMap(URL.init(string:))
            let key = file.objectKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            for attempt in 0...1 {
                try Task.checkCancellation()
                let url: URL
                if attempt == 0, let direct, direct.scheme == "https", direct.host != nil {
                    url = direct
                } else {
                    guard !key.isEmpty else { throw SupportFileTransferError.invalidDownloadURL }
                    url = try await makePresignedDownloadURL(objectKey: key)
                }
                try Task.checkCancellation()
                let (data, response) = try await URLSession.shared.data(for:
                    URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
                let status = (response as? HTTPURLResponse)?.statusCode
                if attempt == 0, !key.isEmpty, status == 401 || status == 403 { continue }
                guard status == 200 else { throw URLError(.badServerResponse) }
                return data
            }
            throw SupportFileTransferError.invalidDownloadURL
        }
    }

    func cachedURL(file: ManagedFileRecord) async -> URL? {
        await cacheManager.local(file)
    }

    func makePresignedDownloadURL(objectKey: String, expires: TimeInterval = 3600) async throws -> URL {
        let trimmed = objectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            throw SupportFileTransferError.emptyObjectKey
        }
        let runtimeConfig = try await ossConfigurationStore.configurationForDownload(using: ossAPI)
        await MainActor.run {
            ossRuntimeConfigurator.updateConfiguration(
                endpoint: runtimeConfig.endpointURL,
                bucket: runtimeConfig.bucketName,
                region: runtimeConfig.region
            )
        }
        return try await ossClient.presignedURL(objectKey: trimmed, expires: expires)
    }

    func list(
        businessType: String? = nil,
        businessID: String? = nil,
        isPublic: Bool? = nil
    ) async throws -> [ManagedFileRecord] {
        try await api.list(businessType: businessType, businessID: businessID, isPublic: isPublic)
    }

    @discardableResult
    func updateBusinessBinding(fileID: Int, businessType: String, businessID: String) async throws -> ManagedFileRecord {
        try await api.updateBusinessBinding(
            ManagedFileBusinessUpdateItem(
                fileId: fileID,
                businessType: businessType,
                businessId: businessID
            )
        )
    }

    func delete(fileID: Int) async throws {
        try await api.delete(fileID: fileID)
    }

    /// `https://{bucket}.{endpointHost}/{objectKey}`
    nonisolated static func makePublicObjectURL(endpoint: String, bucket: String, objectKey: String) -> URL? {
        let key = objectKey.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let bucketTrimmed = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.isEmpty == false, bucketTrimmed.isEmpty == false else { return nil }

        let endpointTrimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        var endpointString = endpointTrimmed
        if endpointString.hasPrefix("//") {
            endpointString = "https:" + endpointString
        }
        guard let endpointURL = URL(string: endpointString),
              let host = endpointURL.host else {
            return nil
        }
        let scheme = endpointURL.scheme ?? "https"
        return URL(string: "\(scheme)://\(bucketTrimmed).\(host)/\(key)")
    }
}
