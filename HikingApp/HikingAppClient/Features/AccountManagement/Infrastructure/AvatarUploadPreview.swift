import UIKit

/// Only the owner can use the just-uploaded crop, and only after an authenticated
/// snapshot approves that exact upload. The preview never participates in HTTP validation.
@MainActor @Observable
final class AvatarUploadPreview {
    static let shared = AvatarUploadPreview()
    nonisolated struct Scope: Equatable, Sendable {
        let server: URL
        let owner: Int64
        var folder: URL {
            HikingFiles.account(owner).appending(path: "Avatar/\(HikingCacheKey.digest([server.absoluteString]))",
                                                directoryHint: .isDirectory)
        }
    }
    nonisolated struct Receipt: Decodable, Equatable {
        let uploadId: UUID
        let sha256: String
        let byteCount: Int
    }
    private struct Pending {
        let scope: Scope
        let uploadID: UUID
        let data: Data
        let until: Date
    }
    private struct Approved {
        let scope: Scope
        let receipt: Receipt
        let variants: Set<String>
        let image: UIImage
    }
    private var pending: Pending?
    private var approved: Approved?
    private var revision: UInt64 = 0
    private var scope: Scope?
    private(set) var generation = UUID()

    func clear() {
        if let scope { try? FileManager.default.removeItem(at: scope.folder) }
        generation = UUID()
        pending = nil
        approved = nil
        revision = 0
        scope = nil
    }

    func stage(_ draft: AvatarDraft, for owner: Scope, generation stamp: UUID) {
        guard HikingCacheConfiguration.uploadReuseEnabled, generation == stamp,
              let id = draft.id.flatMap(UUID.init(uuidString:)), !draft.data.isEmpty,
              draft.created.addingTimeInterval(1800) > Date() else { return }
        pending = Pending(scope: owner, uploadID: id, data: draft.data, until: draft.created.addingTimeInterval(1800))
    }

    /// Only compare signed paths and image transforms explicitly supplied by the owner's
    /// latest snapshot. A renewed signature is not a new image.
    private static func identity(_ raw: String?) -> String? {
        guard let raw, let url = URL(string: raw), url.scheme == "https", url.user == nil,
              url.password == nil, let host = url.host, url.port == nil || url.port == 443 else { return nil }
        let transforms = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { $0.name.lowercased() == "x-oss-process" } ?? []
        guard transforms.count <= 1 else { return nil }
        return host.lowercased() + url.path(percentEncoded: true) + "?" + (transforms.first?.value ?? "")
    }

    func image(_ raw: String?, for owner: Scope) -> UIImage? {
        guard let approved, approved.scope == owner,
              let id = Self.identity(raw), approved.variants.contains(id) else { return nil }
        return approved.image
    }

    func apply(_ result: AvatarState, for owner: Scope, generation stamp: UUID) async {
        guard HikingCacheConfiguration.uploadReuseEnabled, stamp == generation,
              let next = UInt64(result.revision), scope == nil || scope == owner,
              next >= revision else { return }
        scope = owner
        revision = next
        if let item = pending, item.until <= Date() || (item.scope == owner &&
            item.uploadID != result.current?.ownerPreview?.uploadId &&
            item.uploadID != result.pending.flatMap({ UUID(uuidString: $0.uploadId) })) {
            pending = nil
        }
        guard let current = result.current, let receipt = current.ownerPreview,
              let expiry = current.expiresAt, expiry > Date(),
              let small = Self.identity(current.smallUrl), let large = Self.identity(current.largeUrl) else {
            approved = nil
            try? FileManager.default.removeItem(at: owner.folder)
            return
        }
        let image: UIImage
        if let previous = approved, previous.scope == owner, previous.receipt == receipt {
            image = previous.image
        } else {
            approved = nil
            let local = owner.folder.appending(path: "original.jpg")
            let staged = pending.flatMap { $0.scope == owner && $0.uploadID == receipt.uploadId ? $0.data : nil }
            let data: Data
            if let staged { data = staged }
            else {
                guard let saved = try? await Task.detached(priority: .utility, operation: {
                    try HikingFiles.read(local)
                }).value else { return }
                data = saved
            }
            guard data.count == receipt.byteCount,
                  (try? await HikingImageDecoder.shared.validate(data, expectedDigest: receipt.sha256, mime: "image/jpeg")) != nil,
                  let decoded = await HikingImageDecoder.shared.image(data, pixels: 512),
                  !Task.isCancelled, stamp == generation, revision == next, expiry > Date() else { return }
            if staged != nil {
                guard pending?.uploadID == receipt.uploadId else { return }
                try? HikingFiles.prepare(owner.folder)
                try? HikingFiles.write(data, to: local)
                pending = nil
            }
            image = decoded
        }
        approved = Approved(scope: owner, receipt: receipt, variants: [small, large], image: image)
    }
}
