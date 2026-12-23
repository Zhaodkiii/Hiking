import CryptoKit
import Foundation

extension HikingCacheConfiguration {
    // Independent of the public HTTP cache. Consumers must still require a matching grant.
    nonisolated static let uploadReuseEnabled = true
}

/// A digest proves byte equality only. Domain stores must check the account,
/// message or version, visibility and the permitted rendition before exposing bytes.
nonisolated enum HikingUploadReuse {
    static func matches(_ data: Data, sha256: String, byteCount: Int) -> Bool {
        guard !data.isEmpty, data.count == byteCount, sha256.utf8.count == 64 else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256.lowercased()
    }
}
