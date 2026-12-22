import CryptoKit
import Foundation

/// Browsing only. A request with an authentication header never reads or writes this cache.
enum HikingLegacyDiscoveryCache {
    private static let ageLimit = TimeInterval(7 * 24 * 60 * 60)
    private static let entryLimit = 64
    private static let responseLimit = 3 * 1024 * 1024

    struct Entry {
        let data: Data
        let modifiedAt: Date
    }

    static func load(_ url: URL) -> Entry? {
        guard let file = file(for: url),
              let metadata = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = metadata.contentModificationDate, Date().timeIntervalSince(date) <= ageLimit,
              let size = metadata.fileSize, size <= responseLimit,
              let data = try? Data(contentsOf: file) else { return nil }
        return Entry(data: data, modifiedAt: date)
    }

    static func store(_ data: Data, for url: URL) {
        guard data.count <= responseLimit, let file = file(for: url) else { return }
        let folder = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            let keys: Set<URLResourceKey> = [.contentModificationDateKey]
            let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            let dated = entries.compactMap { path -> (URL, Date)? in
                guard let date = (try? path.resourceValues(forKeys: keys))?.contentModificationDate else { return nil }
                return (path, date)
            }.sorted { $0.1 > $1.1 }
            for (index, entry) in dated.enumerated() where index >= entryLimit || Date().timeIntervalSince(entry.1) > ageLimit {
                try? FileManager.default.removeItem(at: entry.0)
            }
        } catch {
            // Browsing continues when the OS clears caches or space is constrained.
        }
    }

    static func remove(_ url: URL) {
        if let file = file(for: url) { try? FileManager.default.removeItem(at: file) }
    }

    private static func file(for url: URL) -> URL? {
        guard let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: "HikingDiscovery", directoryHint: .isDirectory)
            .appending(path: digest + ".json")
    }
}
