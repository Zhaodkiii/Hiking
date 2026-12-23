import Foundation
import CryptoKit

/// Shared transport for signed, single-object PUT grants. The API token never
/// enters this session. Business queues own durable retries and reconcile the
/// server's receipt before resending any bytes.
nonisolated enum HikingDirectUpload {
    /// OSS wire checksum only. Authorization and file identity use separate credentials and digests.
    static func contentMD5(_ data: Data) -> String {
        Data(Insecure.MD5.hash(data: data)).base64EncodedString()
    }

    private static let allowedHeaders: Set<String> = [
        "content-type", "content-length", "content-md5", "x-oss-object-acl", "x-oss-forbid-overwrite"
    ]

    private static let foreground: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    static func request(url: URL, headers: [String: String], mime: String, size: Int) throws -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpMethod = "PUT"
        guard Set(headers.keys.map { $0.lowercased() }).count == headers.count,
              headers.values.allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }) else {
            throw HikingOSSFileError.badResponse
        }
        request.allHTTPHeaderFields = headers
        guard request.value(forHTTPHeaderField: "Content-Type") == mime else {
            throw HikingOSSFileError.badResponse
        }
        return try validate(request, count: size)
    }

    static func isBucket(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && !parts[0].isEmpty &&
            (parts[1].hasPrefix("oss-") || parts[1] == "oss") &&
            parts[2] == "aliyuncs" && parts[3] == "com"
    }

    static func validate(_ input: URLRequest, count: Int) throws -> URLRequest {
        guard count > 0, input.httpMethod == "PUT", let url = input.url,
              url.scheme == "https", let host = url.host?.lowercased(),
              isBucket(host),
              url.user == nil, url.password == nil, url.fragment == nil, url.port == nil || url.port == 443,
              !url.path.isEmpty, url.path != "/", input.httpBody == nil, input.httpBodyStream == nil,
              input.value(forHTTPHeaderField: "Content-Type")?.isEmpty == false,
              input.value(forHTTPHeaderField: "x-oss-object-acl") == "private",
              input.value(forHTTPHeaderField: "x-oss-forbid-overwrite") == "true",
              (input.value(forHTTPHeaderField: "Content-Length") ?? String(count)) == String(count)
        else { throw HikingOSSFileError.badResponse }
        for (field, value) in input.allHTTPHeaderFields ?? [:] {
            guard allowedHeaders.contains(field.lowercased()), !value.contains("\n"), !value.contains("\r") else {
                throw HikingOSSFileError.badResponse
            }
        }
        var request = input
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    @discardableResult
    @concurrent static func put(_ input: URLRequest, bytes: Data,
                                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> HTTPURLResponse {
        let request = try validate(input, count: bytes.count)
        return try await lanes.run {
            let (_, response) = try await foreground.upload(for: request, from: bytes, delegate: Delegate(progress))
            return try await checked(response)
        }
    }

    @discardableResult
    @concurrent static func put(_ input: URLRequest, file: URL, size: Int, session: URLSession? = nil) async throws -> HTTPURLResponse {
        let request = try validate(input, count: size)
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
            throw HikingOSSFileError.corruptFile
        }
        return try await lanes.run {
            let (_, response) = try await (session ?? foreground).upload(for: request, fromFile: file, delegate: Delegate { _ in })
            return try await checked(response)
        }
    }

    private static func checked(_ response: URLResponse) async throws -> HTTPURLResponse {
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw HikingOSSFileError.badResponse }
        try await HikingOSSFiles.check(http)
        return http
    }

    private static let lanes = DirectUploadLanes()

    private final class Delegate: NSObject, URLSessionTaskDelegate, Sendable {
        let progress: @Sendable (Double) -> Void
        init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        }
    }
}

/// Limit foreground memory and radio contention across business modules, even
/// when requests target different OSS hosts. Background tasks use the OS pool.
actor DirectUploadLanes {
    private var active = 0
    private var queue: [(UUID, CheckedContinuation<Void, Error>)] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if active < 2 {
            active += 1
        } else {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                    queue.append((id, waiter))
                }
            } onCancel: { Task { await self.cancel(id) } }
        }
        defer {
            if queue.isEmpty { active -= 1 }
            else { queue.removeFirst().1.resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }

    private func cancel(_ id: UUID) {
        if let index = queue.firstIndex(where: { $0.0 == id }) {
            queue.remove(at: index).1.resume(throwing: CancellationError())
        }
    }
}
