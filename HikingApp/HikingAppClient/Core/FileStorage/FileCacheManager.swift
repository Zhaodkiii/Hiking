import CryptoKit
import Foundation

/// Shared sandbox layout. Only internal constants, UUIDs and digests form directory components.
nonisolated enum HikingFiles {
    static let root = URL.applicationSupportDirectory.appending(path: "Files", directoryHint: .isDirectory)

    static func account(_ id: Int64) -> URL {
        root.appending(path: "account-\(id)", directoryHint: .isDirectory)
    }

    static func prepare(_ folder: URL) throws {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
    }

    static func write(_ data: Data, to url: URL) throws {
        guard !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func read(_ url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }
}

/// 文件缓存管理器：负责本地文件的持久化存储、读取、校验与清理
actor FileCacheManager {

    private let fileManager: FileManager
    private let logger: Logger
    private let baseDirectory: URL
    private var accountNamespace: String = "guest"

    init(fileManager: FileManager = .default, logger: Logger = ConsoleLogger(), root: URL = HikingFiles.root) {
        self.fileManager = fileManager
        self.logger = logger

        self.baseDirectory = root
    }

    private var generation = UUID()
    private struct DownloadKey: Hashable {
        let generation: UUID
        let id: UUID
    }
    private var downloads: [DownloadKey: Task<URL, Error>] = [:]

    private func switchContext() {
        generation = UUID()
        for task in downloads.values { task.cancel() }
        downloads.removeAll()
    }

    func local(_ file: ManagedFileRecord) -> URL? {
        guard let url = cachedFileURL(fileUUID: file.fileUUID, fileName: file.originalName),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              file.fileSize <= 0 || size == file.fileSize else { return nil }
        if let md5 = file.fileMD5, !md5.isEmpty,
           !validateMD5(fileUUID: file.fileUUID, fileName: file.originalName, expectedMD5: md5) { return nil }
        return url
    }

    /// Resolve disk and reserve the download in one actor turn. Signatures are never cache keys.
    func resolve(_ file: ManagedFileRecord, fetch: @Sendable @escaping () async throws -> Data) async throws -> URL {
        try Task.checkCancellation()
        guard let id = UUID(uuidString: file.fileUUID) else { throw CocoaError(.fileReadInvalidFileName) }
        if let url = local(file) { return url }
        let key = DownloadKey(generation: generation, id: id)
        let task: Task<URL, Error>
        if let existing = downloads[key] {
            task = existing
        } else {
            task = Task {
                defer { downloads[key] = nil }
                try Task.checkCancellation()
                let data = try await fetch()
                try Task.checkCancellation()
                guard generation == key.generation else { throw CancellationError() }
                guard !data.isEmpty, file.fileSize <= 0 || data.count == file.fileSize else {
                    throw URLError(.badServerResponse)
                }
                if let md5 = file.fileMD5, !md5.isEmpty {
                    let digest = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard digest.caseInsensitiveCompare(md5) == .orderedSame else {
                        throw SupportFileTransferError.md5Mismatch
                    }
                }
                return try save(data: data, fileUUID: file.fileUUID, fileName: file.originalName)
            }
            downloads[key] = task
        }
        let url = try await task.value
        try Task.checkCancellation()
        guard generation == key.generation else { throw CancellationError() }
        return url
    }

    private var attachments: URL {
        baseDirectory.appending(path: accountNamespace, directoryHint: .isDirectory)
            .appending(path: "Attachments", directoryHint: .isDirectory)
    }

    func cachedFileURL(fileUUID: String, fileName: String) -> URL? {
        let normalizedUUID = fileUUID.lowercased()
        let destination = fileURL(fileUUID: normalizedUUID, fileName: fileName)
        guard let info = try? destination.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, (info.fileSize ?? 0) > 0 else {
            return nil
        }
        return destination
    }

    func activateAccountContext(_ accountID: Int64) {
        switchContext()
        accountNamespace = "account-\(accountID)"
        logger.info("文件缓存已切换到账号命名空间 accountID=\(accountID)", module: .cache)
    }

    func activateGuestContext() {
        switchContext()
        accountNamespace = "guest"
        logger.info("文件缓存已切换到访客命名空间", module: .cache)
    }

    @discardableResult
    func save(data: Data, fileUUID: String, fileName: String) throws -> URL {
        let normalizedUUID = fileUUID.lowercased()
        let directory = directoryURL(for: normalizedUUID)

        try HikingFiles.prepare(directory)
        let destination = fileURL(fileUUID: normalizedUUID, fileName: fileName)
        try HikingFiles.write(data, to: destination)
        logger.debug("文件缓存写入成功，uuid=\(normalizedUUID)，name=\(fileName)", module: .cache)
        return destination
    }

    func validateMD5(fileUUID: String, fileName: String, expectedMD5: String) -> Bool {
        guard let url = cachedFileURL(fileUUID: fileUUID, fileName: fileName),
              let data = try? Data(contentsOf: url) else {
            return false
        }
        let digest = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest.caseInsensitiveCompare(expectedMD5) == .orderedSame
    }

    func remove(fileUUID: String) throws {
        if let id = UUID(uuidString: fileUUID) {
            downloads[DownloadKey(generation: generation, id: id)]?.cancel()
        }
        let directory = directoryURL(for: fileUUID.lowercased())
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
        logger.info("已移除文件缓存目录，uuid=\(fileUUID)", module: .cache)
    }

    func clearAll() throws {
        switchContext()
        guard fileManager.fileExists(atPath: attachments.path) else { return }
        try fileManager.removeItem(at: attachments)
        logger.info("已清理所有文件缓存", module: .cache)
    }

    func cacheStatistics() -> (fileCount: Int, totalBytes: Int64) {
        guard fileManager.fileExists(atPath: attachments.path),
              let enumerator = fileManager.enumerator(
                at: attachments,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
              ) else {
            return (0, 0)
        }

        var fileCount = 0
        var totalBytes: Int64 = 0
        while let fileURL = enumerator.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }
            fileCount += 1
            totalBytes += Int64(values.fileSize ?? 0)
        }
        return (fileCount, totalBytes)
    }

    private func directoryURL(for fileUUID: String) -> URL {
        let key = UUID(uuidString: fileUUID)?.uuidString.lowercased() ?? HikingCacheKey.digest([fileUUID])
        return attachments.appending(path: key, directoryHint: .isDirectory)
    }

    private func fileURL(fileUUID: String, fileName: String) -> URL {
        directoryURL(for: fileUUID).appendingPathComponent(sanitizedFileName(fileName), isDirectory: false)
    }

    private func sanitizedFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let components = raw.components(separatedBy: invalid)
        let collapsed = components.joined(separator: "_")
        return ["", ".", ".."].contains(collapsed) ? "unnamed_file" : collapsed
    }
}
