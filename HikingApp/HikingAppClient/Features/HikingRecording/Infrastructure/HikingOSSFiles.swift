import CryptoKit
import Foundation

nonisolated struct HikingOSSUploadRequest: Codable, Sendable {
    let activityID: UUID
    let clientFileUUID: UUID
    let purpose: String
    let mimeType: String
    let sizeBytes: Int
    let sha256: String

    enum CodingKeys: String, CodingKey {
        case activityID = "activity_id"
        case clientFileUUID = "client_file_uuid"
        case purpose
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
        case sha256
    }
}

nonisolated struct HikingOSSUpload: Decodable, Sendable {
    let uploadID: UUID
    let fileID: UUID
    let state: String
    let url: URL?
    let headers: [String: String]?

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case fileID = "file_id"
        case state, url, headers
    }
}

nonisolated struct HikingOSSFile: Decodable, Sendable {
    let fileID: UUID
    let clientFileUUID: UUID
    let purpose: String
    let mimeType: String
    let sizeBytes: Int
    let sha256: String

    enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case clientFileUUID = "client_file_uuid"
        case purpose
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
        case sha256
    }
}

nonisolated struct HikingOSSDownloadLink: Decodable, Sendable {
    let fileID: UUID
    let url: URL
    let size: Int
    let sha256: String

    enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case url, size, sha256
    }
}

@MainActor
protocol HikingOSSFileAPI {
    func start(_ request: HikingOSSUploadRequest) async throws -> HikingOSSUpload
    func complete(_ uploadID: UUID) async throws -> HikingOSSUpload
    func files(activityID: UUID) async throws -> [HikingOSSFile]
    func links(activityID: UUID, fileIDs: [UUID]) async throws -> [HikingOSSDownloadLink]
}

nonisolated enum HikingOSSFileError: LocalizedError {
    case accountChanged, anotherAccount, busy, objectNotUploaded, badResponse, corruptFile, unsupportedPhoto, unavailable
    case ossStatus(Int), apiStatus(Int), connectionInterrupted, invalidStagingObject

    var errorDescription: String? {
        switch self {
        case .accountChanged: "请登录原账号后重试。"
        case .anotherAccount: "此活动的文件已绑定另一账号。请切回原账号查看。"
        case .busy: "当前活动已有文件传输任务。"
        case .objectNotUploaded: "OSS 尚未收到完整文件。"
        case .badResponse: "文件授权或回执无效，请稍后重试。"
        case .corruptFile: "文件大小或校验值不一致，请重新检查本机文件后重试。"
        case .unsupportedPhoto: "有一张照片的格式无法识别。"
        case .unavailable: "无法访问活动文件，请重新打开活动。"
        case .ossStatus(let status): "OSS 文件传输失败（\(status)），请重试。"
        case .apiStatus(let status): "无法处理文件请求（\(status)），请稍后重试。"
        case .connectionInterrupted: "连接中断，文件已保留在本机，可以重新尝试。"
        case .invalidStagingObject: "上传文件未通过校验，请检查本机文件后重试。"
        }
    }
}

@MainActor
final class HikingOSSFiles {
    nonisolated struct Source: Sendable {
        let fileID: UUID
        let url: URL
        let purpose: String
        let mimeType: String
        var sizeBytes: Int?
        var sha256: String?
    }

    static let directoryName = "OSSFiles"

    private let api: any HikingOSSFileAPI
    private let root: URL
    private let sourceAccount: () async throws -> Int64
    private let transferSession: URLSession
    private let backgroundPhotos: Bool
    private var active = Set<UUID>()

    init(
        api: any HikingOSSFileAPI,
        root: URL,
        sourceAccount: @escaping () async throws -> Int64,
        transferSession: URLSession? = nil
    ) {
        self.api = api
        self.root = root
        self.sourceAccount = sourceAccount
        self.backgroundPhotos = transferSession == nil && api is HikingOSSBackend
        self.transferSession = transferSession ?? Self.makeTransferSession()
    }

    static func makeTransferSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func hasFrozenUpload(activityID: UUID) -> Bool {
        let index = root.appendingPathComponent(activityID.uuidString).appendingPathComponent("sources.json")
        return FileManager.default.fileExists(atPath: index.path)
    }

    func upload(activityID: UUID, accountID: Int64, sources: [Source]) async throws -> [HikingOSSFile] {
        guard active.insert(activityID).inserted else { throw HikingOSSFileError.busy }
        defer { active.remove(activityID) }
        try await requireAccount(accountID)
        let directory = try ownedDirectory(activityID: activityID, accountID: accountID)
        let requests = try freeze(sources, activityID: activityID, in: directory)
        var receipts: [HikingOSSFile] = []
        for request in requests {
            let local = directory.appendingPathComponent(request.clientFileUUID.uuidString)
            receipts.append(try await uploadFile(request, from: local, owner: accountID))
        }
        return receipts
    }

    /// The caller owns the immutable snapshot and its on-disk bytes.
    func uploadSnapshot(activityID: UUID, accountID: Int64, sources: [Source],
                        validate: () throws -> Void = {}) async throws -> [HikingOSSFile] {
        guard active.insert(activityID).inserted else { throw HikingOSSFileError.busy }
        defer { active.remove(activityID) }
        try await requireAccount(accountID)
        try validate()
        try checkOwner(activityID: activityID, accountID: accountID)
        guard !sources.isEmpty else { return [] }
        let existing = try await api.files(activityID: activityID)
        var receipts: [HikingOSSFile] = []
        for source in sources {
            try await requireAccount(accountID)
            try validate()
            if let ready = existing.first(where: { $0.clientFileUUID == source.fileID }) {
                guard ready.purpose == source.purpose, ready.mimeType == source.mimeType else {
                    throw HikingOSSFileError.corruptFile
                }
                if source.purpose != "activity_track" {
                    try Self.verify(source.url, size: ready.sizeBytes, sha256: ready.sha256)
                }
                // The completed track is immutable. Earlier clients can have encoded the same
                // track with a different JSON key order but uploaded it under this stable ID.
                receipts.append(ready)
                continue
            }

            let (size, sha256) = try Self.digest(source.url)
            if let expectedSize = source.sizeBytes, let expectedSHA = source.sha256,
               expectedSize != size || expectedSHA != sha256 {
                throw HikingOSSFileError.corruptFile
            }
            let request = HikingOSSUploadRequest(
                activityID: activityID, clientFileUUID: source.fileID, purpose: source.purpose,
                mimeType: source.mimeType, sizeBytes: size, sha256: sha256
            )
            receipts.append(try await uploadFile(request, from: source.url, owner: accountID, validate: validate))
        }
        return receipts
    }

    func uploadPhoto(_ transfer: HikingPhotoTransfer, owner: Int64, wifiOnly: Bool,
                     prepared: (String) throws -> Void, validate: () throws -> Void) async throws -> HikingOSSFile {
        guard let activityID = UUID(uuidString: transfer.activity) else { throw HikingOSSFileError.unavailable }
        try await requireAccount(owner)
        try checkOwner(activityID: activityID, accountID: owner)
        try validate()
        let request = try await Self.photoRequest(transfer, activityID: activityID)
        try validate()
        try prepared(request.sha256)
        return try await uploadFile(request, from: transfer.file, owner: owner, photoWiFiOnly: wifiOnly, validate: validate)
    }

    @concurrent private static func photoRequest(_ transfer: HikingPhotoTransfer, activityID: UUID) async throws -> HikingOSSUploadRequest {
        let source = try HikingTrackStore.backupPhoto(transfer.id, url: transfer.file)
        let (size, hash) = try digest(transfer.file)
        guard size > 0, size <= 15 * 1024 * 1024 else { throw HikingOSSFileError.unsupportedPhoto }
        return .init(activityID: activityID, clientFileUUID: transfer.id, purpose: source.purpose,
                     mimeType: source.mimeType, sizeBytes: size, sha256: hash)
    }

    private func uploadFile(_ request: HikingOSSUploadRequest, from local: URL, owner: Int64,
                            photoWiFiOnly: Bool? = nil, validate: () throws -> Void = {}) async throws -> HikingOSSFile {
        try await requireAccount(owner)
        try validate()
        let upload = try await api.start(request)
        try await requireAccount(owner)
        try validate()
        if upload.state != "ready" {
            guard upload.state == "pending" else { throw HikingOSSFileError.badResponse }
            let result: HikingOSSUpload
            do {
                result = try await api.complete(upload.uploadID)
            } catch HikingOSSFileError.objectNotUploaded, HikingOSSFileError.invalidStagingObject {
                try await requireAccount(owner)
                try validate()
                if photoWiFiOnly == nil {
                    try Self.verify(local, size: request.sizeBytes, sha256: request.sha256)
                }
                try await put(local, upload: upload, owner: owner, id: request.clientFileUUID, photoWiFiOnly: photoWiFiOnly)
                try await requireAccount(owner)
                try validate()
                result = try await api.complete(upload.uploadID)
            }
            try await requireAccount(owner)
            try validate()
            guard result.uploadID == upload.uploadID, result.fileID == upload.fileID,
                  result.state == "ready" else { throw HikingOSSFileError.badResponse }
        }
        return HikingOSSFile(
            fileID: upload.fileID, clientFileUUID: request.clientFileUUID, purpose: request.purpose,
            mimeType: request.mimeType, sizeBytes: request.sizeBytes, sha256: request.sha256
        )
    }

    func download(activityID: UUID, accountID: Int64) async throws -> [URL] {
        guard active.insert(activityID).inserted else { throw HikingOSSFileError.busy }
        defer { active.remove(activityID) }
        try await requireAccount(accountID)
        try checkOwner(activityID: activityID, accountID: accountID)
        let files = try await api.files(activityID: activityID)
        try await requireAccount(accountID)
        guard !files.isEmpty else { return [] }
        let directory = try ownedDirectory(activityID: activityID, accountID: accountID)
            .appendingPathComponent("downloads", isDirectory: true)
        try Self.createDirectory(directory)
        var urls: [URL] = []
        for file in files {
            try await requireAccount(accountID)
            let destination = directory.appendingPathComponent(file.fileID.uuidString)
            if (try? Self.verify(destination, size: file.sizeBytes, sha256: file.sha256)) == nil {
                let links = try await api.links(activityID: activityID, fileIDs: [file.fileID])
                guard links.count == 1, let link = links.first,
                      link.fileID == file.fileID, link.size == file.sizeBytes, link.sha256 == file.sha256 else {
                    throw HikingOSSFileError.badResponse
                }
                try await requireAccount(accountID)
                let request = try Self.signedRequest(link.url, method: "GET")
                let (temp, response): (URL, URLResponse)
                do {
                    (temp, response) = try await transferSession.download(for: request)
                } catch is URLError {
                    throw HikingOSSFileError.connectionInterrupted
                }
                defer { try? FileManager.default.removeItem(at: temp) }
                try Self.check(response)
                try await requireAccount(accountID)
                try Self.verify(temp, size: file.sizeBytes, sha256: file.sha256)
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
                } else {
                    try FileManager.default.moveItem(at: temp, to: destination)
                }
            }
            urls.append(destination)
        }
        return urls
    }

    private func requireAccount(_ accountID: Int64) async throws {
        try Task.checkCancellation()
        guard try await sourceAccount() == accountID else { throw HikingOSSFileError.accountChanged }
    }

    private func ownedDirectory(activityID: UUID, accountID: Int64) throws -> URL {
        let directory = root.appendingPathComponent(activityID.uuidString, isDirectory: true)
        try Self.createDirectory(directory)
        let ownerURL = directory.appendingPathComponent("owner")
        try checkOwner(activityID: activityID, accountID: accountID)
        if !FileManager.default.fileExists(atPath: ownerURL.path) {
            try Data(String(accountID).utf8).write(to: ownerURL, options: .atomic)
        }
        return directory
    }

    private func checkOwner(activityID: UUID, accountID: Int64) throws {
        let ownerURL = root.appendingPathComponent(activityID.uuidString).appendingPathComponent("owner")
        if FileManager.default.fileExists(atPath: ownerURL.path),
           try String(contentsOf: ownerURL, encoding: .utf8) != String(accountID) {
            throw HikingOSSFileError.anotherAccount
        }
    }

    private func freeze(_ sources: [Source], activityID: UUID, in directory: URL) throws -> [HikingOSSUploadRequest] {
        let index = directory.appendingPathComponent("sources.json")
        if FileManager.default.fileExists(atPath: index.path) {
            return try JSONDecoder().decode([HikingOSSUploadRequest].self, from: Data(contentsOf: index))
        }
        guard !sources.isEmpty, Set(sources.map(\.fileID)).count == sources.count else {
            throw HikingOSSFileError.unavailable
        }
        let requests = try sources.map { source in
            let cached = directory.appendingPathComponent(source.fileID.uuidString)
            if FileManager.default.fileExists(atPath: cached.path) { try FileManager.default.removeItem(at: cached) }
            try FileManager.default.copyItem(at: source.url, to: cached)
            let (size, sha256) = try Self.digest(cached)
            return HikingOSSUploadRequest(
                activityID: activityID, clientFileUUID: source.fileID, purpose: source.purpose,
                mimeType: source.mimeType, sizeBytes: size, sha256: sha256
            )
        }
        try JSONEncoder().encode(requests).write(to: index, options: .atomic)
        return requests
    }

    private func put(_ file: URL, upload: HikingOSSUpload, owner: Int64, id: UUID, photoWiFiOnly: Bool?) async throws {
        guard let url = upload.url else { throw HikingOSSFileError.badResponse }
        var request = try Self.signedRequest(url, method: "PUT")
        let allowedHeaders: Set<String> = ["content-type", "content-md5", "x-oss-object-acl"]
        for (field, value) in upload.headers ?? [:] {
            guard allowedHeaders.contains(field.lowercased()) else { throw HikingOSSFileError.badResponse }
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let photoWiFiOnly {
            request.allowsCellularAccess = !photoWiFiOnly
            if backgroundPhotos {
                try await HikingBackgroundPhotos.shared.put(request, file: file, owner: owner, id: id)
                return
            }
        }
        do {
            let (_, response) = try await transferSession.upload(for: request, fromFile: file)
            try Self.check(response)
        } catch is URLError {
            throw HikingOSSFileError.connectionInterrupted
        }
    }

    private static func createDirectory(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        #else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #endif
    }

    static func signedRequest(_ url: URL, method: String) throws -> URLRequest {
        guard url.scheme == "https", let host = url.host, host.hasSuffix(".aliyuncs.com"),
              url.user == nil, url.password == nil else { throw HikingOSSFileError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = method
        return request
    }

    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw HikingOSSFileError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw HikingOSSFileError.ossStatus(http.statusCode) }
    }

    nonisolated static func verify(_ url: URL, size: Int, sha256: String) throws {
        let result = try digest(url)
        guard result.0 == size, result.1 == sha256 else { throw HikingOSSFileError.corruptFile }
    }

    nonisolated static func digest(_ url: URL) throws -> (Int, String) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var count = 0
        var sha = SHA256()
        while let chunk = try input.read(upToCount: 128 * 1024), !chunk.isEmpty {
            count += chunk.count
            sha.update(data: chunk)
        }
        return (count, sha.finalize().map { String(format: "%02x", $0) }.joined())
    }

    nonisolated private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
