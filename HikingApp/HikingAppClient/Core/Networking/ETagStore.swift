import Foundation
import CryptoKit

/// 本地 ETag 元数据与响应体的持久化抽象（内存或磁盘实现均可）。
protocol ETagStore: Sendable {
    /// 从同一次快照读取验证器和正文，防止并发替换时混用两代数据。
    func snapshot(forKey key: String) -> (metadata: ETagCacheRecord, body: Data)?
    /// 读取缓存元数据（ETag、过期时间等）。
    func record(forKey key: String) -> ETagCacheRecord?
    /// 读取与键关联的完整响应体（供 304 合并）。
    func cachedBody(forKey key: String) -> Data?
    /// 原子写入元数据与 body。
    func store(record: ETagCacheRecord, body: Data, forKey key: String) throws
    /// 删除该键对应的元数据与 body 文件。
    func removeCache(forKey key: String)
}

extension ETagStore {
    /// 仅读取已缓存的 ETag 字符串。
    func etag(forKey key: String) -> String? {
        record(forKey: key)?.etag
    }

    /// 便捷写入：自动填充 `lastUpdated`，可选过期时间。
    func store(etag: String, body: Data, forKey key: String, expirationDate: Date? = nil) throws {
        try store(
            record: ETagCacheRecord(
                etag: etag,
                lastUpdated: Date(),
                expirationDate: expirationDate
            ),
            body: body,
            forKey: key
        )
    }
}

/// 在 Caches 下将 ETag 和正文原子写入同一份 .pair 文件。
struct FileETagStore: ETagStore {
    /// 所有缓存文件的前缀目录。
    let baseDirectory: URL
    let fileManager: FileManager

    /// - Parameter baseDirectory: 为 `nil` 时使用 `Caches/HikingApp.ETagCache`。
    init(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            // 系统缓存目录，随设备清理策略可被清空。
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
            self.baseDirectory = caches.appendingPathComponent("HikingApp.ETagCache", isDirectory: true)
        }
    }

    private struct Pair: Codable {
        let metadata: ETagCacheRecord
        let body: Data
    }

    private func pair(_ key: String) -> Pair? {
        guard let data = try? Data(contentsOf: baseDirectory.appendingPathComponent("\(key).pair")) else { return nil }
        return try? PropertyListDecoder().decode(Pair.self, from: data)
    }

    func snapshot(forKey key: String) -> (metadata: ETagCacheRecord, body: Data)? {
        pair(key).map { ($0.metadata, $0.body) }
    }
    func record(forKey key: String) -> ETagCacheRecord? { pair(key)?.metadata }
    func cachedBody(forKey key: String) -> Data? { pair(key)?.body }

    func store(record: ETagCacheRecord, body: Data, forKey key: String) throws {
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let data = try PropertyListEncoder().encode(Pair(metadata: record, body: body))
        try AtomicFileWriter.write(data, to: baseDirectory.appendingPathComponent("\(key).pair"))
    }

    func removeCache(forKey key: String) {
        try? fileManager.removeItem(at: baseDirectory.appendingPathComponent("\(key).pair"))
        try? fileManager.removeItem(at: baseDirectory.appendingPathComponent("\(key).meta.json", isDirectory: false))
        try? fileManager.removeItem(at: baseDirectory.appendingPathComponent("\(key).body", isDirectory: false))
    }
}

/// 在出站请求上附加 `If-None-Match`，并将 `304` 与本地缓存体合并为完整响应。
struct ETagHTTPInterceptor: Sendable {
    /// 当响应未带可用缓存头时，用于推算本地条目过期的默认 TTL（秒）。
    struct CachePolicy: Sendable {
        let defaultTTL: TimeInterval

        /// 默认 300 秒。
        static let `default` = CachePolicy(defaultTTL: 300)
    }

    let store: ETagStore
    let logger: Logger
    let cachePolicy: CachePolicy

    init(
        store: ETagStore,
        logger: Logger = ConsoleLogger(),
        cachePolicy: CachePolicy = .default
    ) {
        self.store = store
        self.logger = logger
        self.cachePolicy = cachePolicy
    }

    /// 由 URL（含 query）与 `Authorization` 指纹生成稳定键，再 SHA256 十六进制，避免键过长。
    func cacheKey(for request: URLRequest) -> String {
        // 若需按更多请求头区分缓存，可在此扩展 fingerprint。
        let urlString = request.url?.absoluteString ?? "missing_url"
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let variant = ["Accept", "Accept-Language", "Accept-Encoding", "Cookie", "Origin"].map { request.value(forHTTPHeaderField: $0) ?? "" }
        let fingerprint = "\(urlString)|Authorization:\(auth)|\(variant)"
        let digest = SHA256.hash(data: fingerprint.data(using: .utf8) ?? Data())
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // An expired but intact body can still be revalidated. Never send its tag without a body.
    func applyIfNoneMatch(to urlRequest: URLRequest, cacheKey: String, request: SupportNetworkRequest) -> URLRequest {
        var outgoing = urlRequest
        if let snapshot = store.snapshot(forKey: cacheKey), !snapshot.body.isEmpty {
            outgoing.setValue(snapshot.metadata.etag, forHTTPHeaderField: "If-None-Match")
        }
        return outgoing
    }

    func intercept(transportResponse: SupportTransportResponse, cacheKey: String,
                   request: SupportNetworkRequest, sentTag: String?) -> SupportNetworkResponse {
        let response = transportResponse.httpResponse
        let body = transportResponse.data
        let pass = SupportNetworkResponse(data: body, httpResponse: response, didMerge304: false)
        let vary = (response.value(forHTTPHeaderField: "Vary") ?? "").lowercased().split(separator: ",")
        let supported = Set(["accept", "accept-language", "accept-encoding", "authorization", "cookie", "origin"])
        if response.value(forHTTPHeaderField: "Cache-Control")?.lowercased().contains("no-store") == true ||
            !vary.allSatisfy({ supported.contains($0.trimmingCharacters(in: .whitespaces)) }) ||
            response.value(forHTTPHeaderField: "Set-Cookie") != nil || [401,403,404,410].contains(response.statusCode) {
            store.removeCache(forKey: cacheKey)
            return pass
        }
        let tag = response.value(forHTTPHeaderField: "ETag")
        if response.statusCode == 304 {
            guard let sentTag, let snapshot = store.snapshot(forKey: cacheKey),
                  sentTag == snapshot.metadata.etag, tag == nil || tag == sentTag,
                  !snapshot.body.isEmpty else { return pass }
            return SupportNetworkResponse(data: snapshot.body, httpResponse: response, didMerge304: true)
        }
        if response.statusCode == 200 {
            guard let tag, !tag.isEmpty, !body.isEmpty, body.count <= 3 * 1024 * 1024,
                  let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  json["code"] as? Int == 0 else {
                store.removeCache(forKey: cacheKey)
                return pass
            }
            do {
                try store.store(etag: tag, body: body, forKey: cacheKey,
                                expirationDate: computeExpirationDate(from: response, request: request))
            } catch { store.removeCache(forKey: cacheKey) }
        }
        return pass
    }

    /// 判定本地 ETag 缓存何时过期。优先级：`Cache-Control` → `Expires` → 请求/策略的 TTL。
    private func computeExpirationDate(
        from response: HTTPURLResponse,
        request: SupportNetworkRequest
    ) -> Date? {
        // 若存在 Cache-Control，按其语义处理（RFC 7234 的简化实现）。
        if let cacheControl = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() {
            // no-store：立即过期，避免后续请求继续带 If-None-Match。
            if cacheControl.contains("no-store") {
                return Date()
            }

            let directives = cacheControl.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            // max-age：从当前时刻起可缓存的秒数。
            if let directive = directives.first(where: { $0.hasPrefix("max-age=") }),
               let seconds = TimeInterval(directive.replacingOccurrences(of: "max-age=", with: "")) {
                return Date().addingTimeInterval(seconds)
            }
        }

        // Expires：HTTP 日期头，使用固定 locale 与 GMT 解析。
        if let expires = response.value(forHTTPHeaderField: "Expires") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: expires) {
                return date
            }
        }

        // 无上述缓存头：用请求的 etagTTL 或策略默认 TTL；nil 表示不设过期（见 ETagCacheRecord.isExpired）。
        let ttl = request.strategy.etagTTL ?? cachePolicy.defaultTTL
        return ttl > 0 ? Date().addingTimeInterval(ttl) : nil
    }
}
