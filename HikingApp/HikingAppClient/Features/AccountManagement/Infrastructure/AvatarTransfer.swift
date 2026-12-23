import CryptoKit
import SwiftUI

nonisolated struct AvatarState: Decodable {
    struct Current: Decodable {
        let smallUrl: String?
        let largeUrl: String?
        let ownerPreview: AvatarUploadPreview.Receipt?
        let expiresAt: Date?

        private enum CodingKeys: String, CodingKey { case smallUrl, largeUrl, ownerPreview, expiresAt }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            smallUrl = try c.decodeIfPresent(String.self, forKey: .smallUrl)
            largeUrl = try c.decodeIfPresent(String.self, forKey: .largeUrl)
            ownerPreview = try? c.decode(AvatarUploadPreview.Receipt.self, forKey: .ownerPreview)
            let raw = try? c.decode(String.self, forKey: .expiresAt)
            expiresAt = raw.flatMap {
                (try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date($0, strategy: .iso8601))
            }
        }
    }
    let current: Current?
    let pending: AvatarOperation?
    let lastResult: AvatarOperation?
    let revision: String
    let avatarRevision: String
    let canUpload: Bool
}

nonisolated struct AvatarOperation: Decodable {
    struct Grant: Decodable {
        let url: URL
        let headers: [String: String]
    }
    let state: String
    let uploadId: String
    let upload: Grant?
    let reasonCode: String?
}

nonisolated struct AvatarDraft: Codable {
    let data: Data
    let side: Int
    let revision: String
    let key: String
    let created: Date
    var id: String?

    struct Metadata: Encodable {
        let expectedRevision: String
        let mime = "image/jpeg"
        let byteCount, width, height: Int
        let sha256, md5Base64: String
    }

    var metadata: Metadata {
        Metadata(expectedRevision: revision, byteCount: data.count, width: side, height: side,
                 sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                 md5Base64: Data(Insecure.MD5.hash(data: data)).base64EncodedString())
    }
}

private final class AvatarUploadDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let update: @MainActor @Sendable (Double) -> Void
    init(_ update: @escaping @MainActor @Sendable (Double) -> Void) { self.update = update }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                                totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        Task { @MainActor in update(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor @Observable
final class AvatarTransfer {
    let api: DestinationAPI
    var state: AvatarState?
    var progress: Double?
    var localUploadID: String?
    var warning: String?
    var retry = false
    private var running: Task<Void, Never>?
    private let file: URL
    let scope: AvatarUploadPreview.Scope
    private var generation = UUID()

    init(api: DestinationAPI, owner: Int64) {
        self.api = api
        scope = .init(server: api.baseURL, owner: owner)
        file = URL.cachesDirectory.appending(path: "avatar-\(owner).draft")
    }

    func refresh() async {
        let stamp = generation
        let previewStamp = AvatarUploadPreview.shared.generation
        guard api.accountID == scope.owner else { return }
        do {
            let result: AvatarState = try await api.send("", method: "GET", body: nil as String?, avatar: true)
            guard !Task.isCancelled, stamp == generation else { return }
            await AvatarUploadPreview.shared.apply(result, for: scope, generation: previewStamp)
            guard !Task.isCancelled, stamp == generation, previewStamp == AvatarUploadPreview.shared.generation,
                  (UInt64(result.revision) ?? 0) >= (UInt64(state?.revision ?? "") ?? 0) else { return }
            state = result
            if let bytes = try? Data(contentsOf: file),
               let draft = try? PropertyListDecoder().decode(AvatarDraft.self, from: bytes) {
                if Date().timeIntervalSince(draft.created) >= 1800 ||
                    (draft.id != nil && draft.id != result.pending?.uploadId) ||
                    (draft.id != nil && result.pending?.state != "allocated") {
                    discard()
                } else { retry = true }
            }
        } catch {
            if !Task.isCancelled && state == nil { warning = "暂时无法获取头像，请重试。" }
        }
    }

    private func discard() {
        try? FileManager.default.removeItem(at: file)
        retry = false
    }

    static func clearDraft(owner: Int64) {
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "avatar-\(owner).draft"))
    }

    func stop() {
        generation = UUID()
        running?.cancel()
        progress = nil
    }

    func upload(_ image: Data, side: Int) {
        guard let state else { return }
        start(AvatarDraft(data: image, side: side, revision: state.revision,
                          key: UUID().uuidString, created: Date()))
    }

    func resume() {
        guard let bytes = try? Data(contentsOf: file),
              let draft = try? PropertyListDecoder().decode(AvatarDraft.self, from: bytes),
              Date().timeIntervalSince(draft.created) < 1800 else { discard(); return }
        start(draft)
    }

    private func persist(_ draft: AvatarDraft) throws {
        try PropertyListEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
    }

    private func complete(_ id: String) async throws {
        let _: AvatarOperation = try await api.send("uploads/\(id)/complete/", method: "POST",
                                                     body: [String:String](), avatar: true)
    }

    private func start(_ original: AvatarDraft) {
        stop()
        let stamp = generation
        warning = nil
        let previewStamp = AvatarUploadPreview.shared.generation
        localUploadID = original.id
        progress = 0
        running = Task {
            var draft = original
            do {
                try Task.checkCancellation()
                try persist(draft)
                var op: AvatarOperation
                if let id = draft.id {
                    op = try await api.send("uploads/\(id)/", method: "GET", body: nil as String?, avatar: true)
                } else {
                    op = try await api.send("uploads/", method: "POST", body: draft.metadata, key: draft.key, avatar: true)
                    try Task.checkCancellation()
                    localUploadID = op.uploadId
                    draft.id = op.uploadId
                    try persist(draft)
                }
                try Task.checkCancellation()
                if op.state == "allocated" {
                    // A previous PUT may have succeeded even if its response was lost.
                    if op.upload == nil {
                        do {
                            try await complete(op.uploadId)
                        } catch DestinationAPIError.http(409, "OBJECT_MISSING") {
                            op = try await api.send("uploads/\(op.uploadId)/renew/", method: "POST",
                                                    body: [String:String](), avatar: true)
                        }
                    }
                    if let grant = op.upload {
                        try Task.checkCancellation()
                        guard grant.url.scheme == "https", grant.url.user == nil else { throw URLError(.badURL) }
                        var request = URLRequest(url: grant.url, timeoutInterval: 60)
                        request.httpMethod = "PUT"
                        for (name, value) in grant.headers { request.setValue(value, forHTTPHeaderField: name) }
                        let session = URLSession(configuration: .ephemeral)
                        defer { session.invalidateAndCancel() }
                        let delegate = AvatarUploadDelegate { value in
                            guard self.generation == stamp, self.progress != nil else { return }
                            self.progress = value
                        }
                        let (_, response) = try await session.upload(for: request, from: draft.data, delegate: delegate)
                        guard let status = (response as? HTTPURLResponse)?.statusCode,
                              (200...299).contains(status) || status == 409 else { throw URLError(.badServerResponse) }
                        try Task.checkCancellation()
                        try await complete(op.uploadId)
                    }
                }
                try Task.checkCancellation()
                AvatarUploadPreview.shared.stage(draft, for: scope, generation: previewStamp)
                discard()
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case DestinationAPIError.http(409, _), DestinationAPIError.http(412, _):
                    discard()
                    warning = "其他设备已更改头像，请查看最新状态后重新选择。"
                case DestinationAPIError.http(422, _), DestinationAPIError.http(410, _):
                    discard()
                    warning = "图片无效或上传已过期，请重新选择。"
                default:
                    retry = true
                    warning = "上传未完成，请检查网络后重试。"
                }
            }
            guard stamp == generation else { return }
            await refresh()
            guard stamp == generation else { return }
            progress = nil
        }
    }

    func remove(cancelOnly: Bool) async {
        stop()
        warning = nil
        let draft = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode(AvatarDraft.self, from: $0) }
        discard()
        do {
            if cancelOnly {
                if let id = draft == nil ? state?.pending?.uploadId : draft?.id {
                    let _: AvatarOperation = try await api.send("uploads/\(id)/", method: "DELETE",
                                                               body: nil as String?, avatar: true)
                }
            } else if let revision = state?.revision {
                state = try await api.send("", method: "DELETE", body: nil as String?, avatar: true,
                                           ifMatch: "\"\(revision)\"")
            }
        } catch { warning = "操作未完成，请刷新并确认当前状态。" }
        await refresh()
    }
}
