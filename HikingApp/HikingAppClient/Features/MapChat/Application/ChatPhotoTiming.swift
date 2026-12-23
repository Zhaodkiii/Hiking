import Foundation
import CryptoKit

/// Opt in for a single Debug launch. No account, photo, text, URL or raw identifiers.
nonisolated enum ChatPhotoTiming {
    #if DEBUG
    private static let queue = DispatchQueue(label: "chat.photo.timing", qos: .utility)
    private static let output: URL? = {
        guard let raw = ProcessInfo.processInfo.environment["HK_PHOTO_TIMING"], let id = UUID(uuidString: raw) else { return nil }
        return URL.cachesDirectory.appending(path: "chat-photo-" + id.uuidString + ".jsonl")
    }()
    private static func token(_ raw: String) -> String {
        guard UUID(uuidString: raw) != nil else { return "" }
        return SHA256.hash(data: Data(raw.lowercased().utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
    #endif

    static func mark(_ stage: StaticString, _ id: String, link: String = "", n: Int = 0) {
        #if DEBUG
        guard let output, !id.isEmpty else { return }
        let tick = DispatchTime.now().uptimeNanoseconds
        let time = Date().timeIntervalSince1970
        queue.async {
            let record: [String: Any] = ["stage": stage.description, "id": token(id), "link": token(link),
                "n": n, "ms": Double(tick) / 1_000_000, "utc": time]
            guard var bytes = try? JSONSerialization.data(withJSONObject: record) else { return }
            bytes.append(10)
            if !FileManager.default.fileExists(atPath: output.path) {
                _ = FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete])
            }
            guard let file = try? FileHandle(forWritingTo: output) else { return }
            defer { try? file.close() }
            guard let end = try? file.seekToEnd(), end < 1_048_576 else { return }
            try? file.write(contentsOf: bytes)
        }
        #endif
    }
}
