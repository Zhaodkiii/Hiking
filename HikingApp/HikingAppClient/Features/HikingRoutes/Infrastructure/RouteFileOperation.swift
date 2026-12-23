import Foundation
import CryptoKit

/// The successful result has the original domain shape. A 202 instead carries
/// a durable operation ID. Never confuse a partial status with published data.
enum RouteFileOperation<Value: Decodable>: Decodable {
    case pending(UUID, Int)
    case ready(Value)

    private enum CodingKeys: String, CodingKey { case operationId, state, retryAfterSeconds }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        if box.contains(.operationId) {
            guard try box.decode(String.self, forKey: .state) == "pending" else { throw DestinationAPIError.response }
            self = .pending(try box.decode(UUID.self, forKey: .operationId),
                            try box.decodeIfPresent(Int.self, forKey: .retryAfterSeconds) ?? 1)
        } else {
            self = .ready(try Value(from: decoder))
        }
    }
}

extension DestinationAPI {
    func waitForRoute<Value: Decodable>(_ reply: RouteFileOperation<Value>, at path: String) async throws -> Value {
        var status = reply
        var operation: UUID?
        for step in 0...16 {
            try Task.checkCancellation()
            switch status {
            case .ready(let result): return result
            case .pending(let id, let hint):
                guard operation == nil || id == operation else { throw DestinationAPIError.response }
                operation = id
                guard step < 16 else { throw URLError(.timedOut) }
                // The first response usually arrives while the worker is already running.
                // Respect longer server delays and back off if the job is still pending.
                let delay: Duration = step == 0 && hint == 1
                    ? .milliseconds(350) : .seconds(min(30, max(hint, 1 << min(3, step / 3))))
                try await Task.sleep(for: delay)
                status = try await send("\(path)operations/\(id.uuidString.lowercased())/", method: "GET",
                                        body: nil as String?, authenticated: true)
            }
        }
        throw URLError(.timedOut)
    }
}

/// Store only the idempotency key, never GPX bytes, route names, or signed
/// credentials. A restart recovers a previously accepted preview by key.
struct RoutePreviewAttempt {
    private let url: URL
    let key: String
    let resumed: Bool

    init(server: URL, owner: Int64, manifest: Data, sourceDigest: String) throws {
        var hash = SHA256()
        hash.update(data: Data("\(server.absoluteString)/\(owner)/\(sourceDigest)/".utf8))
        hash.update(data: manifest)
        let identity = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let url = URL.cachesDirectory.appending(path: "preview-\(identity).key")
        self.url = url
        if let prior = try? String(contentsOf: url, encoding: .utf8), UUID(uuidString: prior) != nil {
            key = prior
            resumed = true
        } else {
            key = UUID().uuidString
            resumed = false
            try Data(key.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    func finish() {
        if (try? String(contentsOf: url, encoding: .utf8)) == key {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

nonisolated struct GPXUploadSource: Sendable {
    let bytes: Data
    let digest: String

    @concurrent static func prepare(_ text: String?) async throws -> Self? {
        guard let text else { return nil }
        try Task.checkCancellation()
        let bytes = Data(text.utf8)
        guard !bytes.isEmpty else { throw HikingOSSFileError.corruptFile }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try Task.checkCancellation()
        return Self(bytes: bytes, digest: digest)
    }
}
