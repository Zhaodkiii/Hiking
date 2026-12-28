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

    @concurrent func prepareMetadata() async -> Metadata { metadata }

    var metadata: Metadata {
        Metadata(expectedRevision: revision, byteCount: data.count, width: side, height: side,
                 sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                 md5Base64: HikingDirectUpload.contentMD5(data))
    }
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
        file = Self.draftURL(server: api.baseURL, owner: owner)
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
            if !Task.isCancelled && state == nil { warning = L10n.ui("暂时无法获取头像，请重试。") }
        }
    }

    private func discard() {
        try? FileManager.default.removeItem(at: file)
        retry = false
    }

    private static func draftURL(server: URL, owner: Int64) -> URL {
        let origin = SHA256.hash(data: Data(server.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return HikingFiles.account(owner).appending(path: "Avatar/\(origin).draft")
    }

    static func clearDraft(server: URL, owner: Int64) {
        try? FileManager.default.removeItem(at: draftURL(server: server, owner: owner))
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
        try HikingFiles.prepare(file.deletingLastPathComponent())
        try HikingFiles.write(PropertyListEncoder().encode(draft), to: file)
    }

    private func complete(_ id: String, uploaded: Bool = false) async throws {
        let operation: AvatarOperation = try await api.send("uploads/\(id)/complete/", method: "POST",
            body: uploaded ? ["uploaded": true] : [String: Bool](), avatar: true)
        guard operation.uploadId == id, operation.state == "active" else { throw HikingOSSFileError.badResponse }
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
                guard api.accountID == scope.owner else { throw HikingOSSFileError.accountChanged }
                try persist(draft)
                let metadata = await draft.prepareMetadata()
                try Task.checkCancellation()
                var op: AvatarOperation
                if let id = draft.id {
                    op = try await api.send("uploads/\(id)/", method: "GET", body: nil as String?, avatar: true)
                } else {
                    op = try await api.send("uploads/", method: "POST", body: metadata, key: draft.key, avatar: true)
                    try Task.checkCancellation()
                    localUploadID = op.uploadId
                    draft.id = op.uploadId
                    try persist(draft)
                }
                try Task.checkCancellation()
                guard draft.id == op.uploadId else { throw HikingOSSFileError.badResponse }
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
                        guard draft.id == op.uploadId, api.accountID == scope.owner,
                              !draft.data.isEmpty,
                              grant.headers.first(where: { $0.key.lowercased() == "content-md5" })?.value == metadata.md5Base64
                        else { throw HikingOSSFileError.badResponse }
                        let request = try HikingDirectUpload.request(url: grant.url, headers: grant.headers,
                            mime: "image/jpeg", size: draft.data.count)
                        var uploaded = false
                        do {
                            try await HikingDirectUpload.put(request, bytes: draft.data) { [weak self] value in
                                Task { @MainActor in
                                    guard let self, self.generation == stamp, self.progress != nil else { return }
                                    self.progress = value
                                }
                            }
                            uploaded = true
                        } catch HikingOSSFileError.ossStatus(409) {
                            // Reconcile a lost response against the already committed object.
                        }
                        try Task.checkCancellation()
                        try await complete(op.uploadId, uploaded: uploaded)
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
                    warning = L10n.ui("其他设备已更改头像，请查看最新状态后重新选择。")
                case DestinationAPIError.http(422, _), DestinationAPIError.http(410, _):
                    discard()
                    warning = L10n.ui("图片无效或上传已过期，请重新选择。")
                default:
                    retry = true
                    warning = L10n.ui("上传未完成，请检查网络后重试。")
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
        } catch { warning = L10n.ui("操作未完成，请刷新并确认当前状态。") }
        await refresh()
    }
}
