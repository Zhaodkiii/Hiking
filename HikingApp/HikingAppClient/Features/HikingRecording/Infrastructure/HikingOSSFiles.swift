import CryptoKit
import ImageIO
import Foundation

nonisolated struct HikingOSSUploadRequest: Encodable, Sendable {
    let activityID: UUID
    let clientFileUUID: UUID
    let purpose: String
    let mimeType: String
    let sizeBytes: Int
    let sha256: String
    var contentMD5: String?
    var width: Int?
    var height: Int?

    enum CodingKeys: String, CodingKey {
        case width, height
        case contentMD5 = "content_md5"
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
    var isNew: Bool?
    var clientFileUUID: UUID?
    var sizeBytes: Int?
    var sha256: String?

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case fileID = "file_id"
        case state, url, headers
        case isNew = "is_new"
        case clientFileUUID = "client_file_uuid"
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
}

nonisolated enum HikingOSSFileError: LocalizedError {
    case accountChanged, anotherAccount, busy, badResponse, corruptFile, unsupportedPhoto, unavailable
    case ossStatus(Int), apiStatus(Int), connectionInterrupted
    case retryAfter(TimeInterval)

    var retryDelay: TimeInterval? {
        if case .retryAfter(let seconds) = self { return seconds }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .accountChanged: L10n.ui("请登录原账号后重试。")
        case .anotherAccount: L10n.ui("此活动的文件已绑定另一账号。请切回原账号查看。")
        case .busy: L10n.ui("当前活动已有文件传输任务。")
        case .badResponse: L10n.ui("文件授权或回执无效，请稍后重试。")
        case .corruptFile: L10n.ui("文件大小或校验值不一致，请重新检查本机文件后重试。")
        case .unsupportedPhoto: L10n.ui("有一张照片的格式无法识别。")
        case .unavailable: L10n.ui("无法访问活动文件，请重新打开活动。")
        case .retryAfter, .ossStatus: L10n.ui("暂时无法传输文件，将自动重试。")
        case .apiStatus(let status): status == 401 ? L10n.ui("请登录原账号继续同步。") : L10n.ui("暂时无法处理文件请求，请稍后重试。")
        case .connectionInterrupted: L10n.ui("连接中断，文件已保留在本机，可以重新尝试。")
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
        var width: Int?
        var height: Int?
    }

    private let api: any HikingOSSFileAPI
    private let sourceAccount: () async throws -> Int64
    private let transferSession: URLSession?
    private let backgroundPhotos: Bool

    init(
        api: any HikingOSSFileAPI,
        sourceAccount: @escaping () async throws -> Int64,
        transferSession: URLSession? = nil
    ) {
        self.api = api
        self.sourceAccount = sourceAccount
        self.backgroundPhotos = transferSession == nil && api is HikingOSSBackend
        self.transferSession = transferSession
    }

    static func makeTransferSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    // The stable client UUID and digest resolve the original session on retries.
    func uploadTrack(activityID: UUID, owner: Int64, file: URL, size: Int, sha256: String, md5: String,
                     validate: () throws -> Void) async throws -> UUID {
        let request = HikingOSSUploadRequest(activityID: activityID, clientFileUUID: activityID,
                                             purpose: "activity_track", mimeType: "application/gzip",
                                             sizeBytes: size, sha256: sha256, contentMD5: md5)
        return try await uploadFile(request, from: file, owner: owner, validate: validate)
    }

    func uploadPhoto(_ transfer: HikingPhotoTransfer, owner: Int64, wifiOnly: Bool,
                     prepared: (String) throws -> Void, validate: () throws -> Void) async throws -> UUID {
        guard let activityID = UUID(uuidString: transfer.activity) else { throw HikingOSSFileError.unavailable }
        try await requireAccount(owner)
        try validate()
        let request = try await Self.photoRequest(transfer, activityID: activityID)
        try validate()
        try prepared(request.sha256)
        return try await uploadFile(request, from: transfer.file, owner: owner, photoWiFiOnly: wifiOnly, validate: validate)
    }

    @concurrent private static func photoRequest(_ transfer: HikingPhotoTransfer, activityID: UUID) async throws -> HikingOSSUploadRequest {
        let source = try HikingTrackStore.backupPhoto(transfer.id, url: transfer.file)
        let (size, hash, md5) = try inspect(transfer.file, withMD5: true)
        guard size > 0, let width = source.width, let height = source.height else {
            throw HikingOSSFileError.unsupportedPhoto
        }
        return .init(activityID: activityID, clientFileUUID: transfer.id, purpose: source.purpose,
                     mimeType: source.mimeType, sizeBytes: size, sha256: hash, contentMD5: md5, width: width, height: height)
    }

    private func uploadFile(_ request: HikingOSSUploadRequest, from local: URL, owner: Int64,
                            photoWiFiOnly: Bool? = nil, validate: () throws -> Void = {}) async throws -> UUID {
        try await requireAccount(owner)
        try validate()
        let upload = try await api.start(request)
        try await requireAccount(owner)
        try validate()
        func check(_ result: HikingOSSUpload) throws {
            guard result.uploadID == upload.uploadID, result.fileID == upload.fileID,
                  result.clientFileUUID == request.clientFileUUID, result.sizeBytes == request.sizeBytes,
                  result.sha256 == request.sha256 else { throw HikingOSSFileError.badResponse }
        }
        try check(upload)
        // A committed response lost in transit is recovered by the same client ID.
        // A local PUT receipt avoids retransmitting bytes after a failed metadata request.
        let receipt = "hiking.put.\(owner).\(upload.uploadID.uuidString)"
        let cache = UserDefaults.standard
        if upload.state == "ready" {
            cache.removeObject(forKey: receipt)
            return upload.fileID
        }
        guard upload.state == "pending" else { throw HikingOSSFileError.badResponse }
        if cache.string(forKey: receipt) != request.sha256 {
            do {
                try await put(local, upload: upload, manifest: request, owner: owner, photoWiFiOnly: photoWiFiOnly)
            } catch HikingOSSFileError.ossStatus(409) {
                // Only a reissued write-once grant can already contain this MD5-bound object.
                guard upload.isNew == false else { throw HikingOSSFileError.badResponse }
            }
            cache.set(request.sha256, forKey: receipt)
        }
        try await requireAccount(owner)
        try validate()
        let result = try await api.complete(upload.uploadID)
        try await requireAccount(owner)
        try validate()
        try check(result)
        guard result.state == "ready" else { throw HikingOSSFileError.badResponse }
        cache.removeObject(forKey: receipt)
        return result.fileID
    }

    private func requireAccount(_ accountID: Int64) async throws {
        try Task.checkCancellation()
        guard try await sourceAccount() == accountID else { throw HikingOSSFileError.accountChanged }
    }

    private func put(_ file: URL, upload: HikingOSSUpload, manifest: HikingOSSUploadRequest,
                     owner: Int64, photoWiFiOnly: Bool?) async throws {
        guard let url = upload.url, let headers = upload.headers else { throw HikingOSSFileError.badResponse }
        var request = try HikingDirectUpload.request(url: url, headers: headers, mime: manifest.mimeType, size: manifest.sizeBytes)
        guard let digest = manifest.contentMD5, request.value(forHTTPHeaderField: "Content-MD5") == digest
        else { throw HikingOSSFileError.badResponse }
        if let photoWiFiOnly {
            request.allowsCellularAccess = !photoWiFiOnly
            if backgroundPhotos {
                try await HikingBackgroundPhotos.shared.put(request, file: file, owner: owner, id: manifest.clientFileUUID)
                return
            }
        }
        do {
            try await HikingDirectUpload.put(request, file: file, size: manifest.sizeBytes, session: transferSession)
        } catch is URLError {
            try Task.checkCancellation()
            throw HikingOSSFileError.connectionInterrupted
        }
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
        try checkRetryAfter(http)
        guard (200..<300).contains(http.statusCode) else { throw HikingOSSFileError.ossStatus(http.statusCode) }
    }

    static func checkRetryAfter(_ http: HTTPURLResponse) throws {
        guard [429, 503].contains(http.statusCode),
              let seconds = RetryAfterParser.parseSeconds(from: http.value(forHTTPHeaderField: "Retry-After")),
              seconds.isFinite else { return }
        throw HikingOSSFileError.retryAfter(seconds)
    }

    nonisolated static func verify(_ url: URL, size: Int, sha256: String) throws {
        let result = try digest(url)
        guard result.0 == size, result.1 == sha256 else { throw HikingOSSFileError.corruptFile }
    }

    nonisolated static func digest(_ url: URL) throws -> (Int, String) {
        let (size, hash, _) = try inspect(url, withMD5: false)
        return (size, hash)
    }

    nonisolated static func inspect(_ url: URL, withMD5: Bool) throws -> (Int, String, String?) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var count = 0
        var sha = SHA256()
        var md5 = withMD5 ? Insecure.MD5() : nil
        while let chunk = try input.read(upToCount: 128 * 1024), !chunk.isEmpty {
            count += chunk.count
            sha.update(data: chunk)
            md5?.update(data: chunk)
        }
        return (count, sha.finalize().map { String(format: "%02x", $0) }.joined(), md5.map { Data($0.finalize()).base64EncodedString() })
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
