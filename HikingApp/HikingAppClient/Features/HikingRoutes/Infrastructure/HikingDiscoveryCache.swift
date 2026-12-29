import Foundation

/// Only explicitly registered anonymous reads use this path. Authenticated APIs keep their domain protocol.
nonisolated struct DiscoveryPolicy: Sendable {
    let fresh: TimeInterval
    let ceiling: TimeInterval
    let memoryOnly: Bool

    init?(path: String, search: Bool) {
        let p = path.split(separator: "/").map(String.init)
        func id(_ n: Int) -> Bool { p.indices.contains(n) && UUID(uuidString: p[n]) != nil }
        guard path.hasSuffix("/"), !path.contains("//") else { return nil }
        memoryOnly = search
        if search {
            guard p == ["routes"] || p == ["destinations"] else { return nil }
            (fresh, ceiling) = (600, 7200)
        } else if p == ["regions"] {
            (fresh, ceiling) = (86400, 604800)
        } else if p == ["map-window"] || p == ["routes"] || (p.count == 3 && p.first == "destinations" && id(1) && p.last == "routes") {
            (fresh, ceiling) = (300, 86400)
        } else if p == ["destinations"] || (p.count == 2 && p.first == "destinations" && id(1)) {
            (fresh, ceiling) = (1800, 604800)
        } else if (p.count == 2 && ["routes", "route-versions"].contains(p[0]) && id(1))
                    || (p.count == 4 && p[0] == "routes" && id(1) && p[2] == "versions" && Int(p[3]) != nil) {
            (fresh, ceiling) = (3600, 604800)
        } else { return nil }
    }
}

nonisolated struct DiscoveryLifetime {
    let freshUntil: Date
    let previewUntil: Date
    let fallbackUntil: Date
    let validatedAt: Date
    let headers: [String:String]

    init?(_ entry: HikingCacheEntry, policy: DiscoveryPolicy) {
        let headers = entry.metadata
        let controls = (headers["cache-control"] ?? "").lowercased().split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let vary = (headers["vary"] ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let known = Set(["origin","authorization","cookie","accept-encoding","accept-language","accept"])
        guard !controls.isEmpty, !controls.contains("no-store"), vary.allSatisfy(known.contains) else { return nil }
        func seconds(_ name: String) -> Double? {
            let values = controls.filter { $0.hasPrefix(name + "=") }
            guard !values.isEmpty else { return nil }
            guard values.count == 1, let value = UInt64(values[0].dropFirst(name.count+1)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))) else { return 0 }
            return Double(value)
        }
        func date(_ key: String) -> Date? {
            guard let raw = headers[key] else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return formatter.date(from: raw)
        }
        let origin = date("date") ?? entry.storedAt
        let age = max(0, entry.storedAt.timeIntervalSince(origin), Double(headers["age"] ?? "0") ?? policy.ceiling)
        let start = entry.storedAt.addingTimeInterval(-age)
        let life = min(policy.fresh, seconds("max-age") ?? date("expires")?.timeIntervalSince(origin) ?? policy.fresh)
        let revalidate = controls.contains { $0.hasPrefix("no-cache") }
        let strict = revalidate || controls.contains("must-revalidate")
        let ceiling = headers["empty-search"] == "1" ? min(60, policy.ceiling) : policy.ceiling
        let ttl = revalidate ? 0 : min(ceiling, max(0, life))
        freshUntil = start.addingTimeInterval(ttl)
        previewUntil = start.addingTimeInterval(min(ceiling, ttl + (strict ? 0 : seconds("stale-while-revalidate") ?? 0)))
        let fallback = seconds("stale-if-error") ?? 0
        fallbackUntil = start.addingTimeInterval(min(ceiling, ttl + (strict ? 0 : fallback)))
        validatedAt = start
        self.headers = headers
    }

    static func metadata(_ http: HTTPURLResponse, merging previous: [String:String] = [:]) -> [String:String] {
        var result = previous
        result["age"] = nil
        result["date"] = nil
        for name in ["cache-control","age","date","expires","etag","last-modified","vary"] {
            if let value = http.value(forHTTPHeaderField: name) { result[name] = value }
        }
        return result
    }
}

@MainActor
final class HikingDiscoveryReader {
    enum Intent { case normal, refresh, localOnly }
    @TaskLocal static var intent: Intent = .normal
    @TaskLocal static var preview: (@MainActor @Sendable (Any, Date) -> Void)?
    static let shared = HikingDiscoveryReader()
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let now: () -> Date
    private let cache: HikingCache
    private let transport: Transport
    private var volatile: [String:HikingCacheEntry] = [:]
    private var active: [String:Flight] = [:]
    private var cooldown: [String:Date] = [:]
    private var epoch = UUID()

    private final class Flight {
        var task: Task<Void, Never>?
        var subscribers: [UUID:CheckedContinuation<Data, Error>] = [:]
    }

    init(cache: HikingCache = .shared, now: @escaping () -> Date = { Date() }, transport: Transport? = nil) {
        self.now = now
        self.cache = cache
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        self.transport = transport ?? { try await session.data(for: $0) }
    }

    func invalidateSearch() { volatile.removeAll() }

    func reset() {
        epoch = UUID()
        volatile.removeAll()
        cooldown.removeAll()
        let current = active
        active.removeAll()
        for flight in current.values {
            flight.task?.cancel()
            for continuation in flight.subscribers.values { continuation.resume(throwing: CancellationError()) }
        }
    }

    func read<Value>(_ request: URLRequest, policy: DiscoveryPolicy, owner: Int64?, onCache: ((Date?) -> Void)?,
                     decode: @escaping (Data) throws -> Value) async throws -> Value {
        guard let url = request.url, request.httpMethod == "GET",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil, url.user == nil, url.password == nil else { throw DestinationAPIError.response }
        var request = request
        let language = request.value(forHTTPHeaderField: "Accept-Language") ?? Locale.preferredLanguages.first ?? "zh-Hans"
        request.setValue(language, forHTTPHeaderField: "Accept-Language")
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 8
        // A new publication can affect a cached cluster even if the response contains no IDs.
        let resource = url.lastPathComponent == "map-window"
            ? url.absoluteString + "#" + (UserDefaults.standard.string(forKey: "home.window.revision") ?? "0")
            : url.absoluteString
        let key = HikingCacheKey(.api, scope: "public", parts: [resource, language, request.value(forHTTPHeaderField: "Accept") ?? "",
            policy.memoryOnly ? owner.map(String.init) ?? "visitor" : "anonymous"])
        let initial = epoch
        let generation = await cache.generation(for: key)
        var old = policy.memoryOnly ? volatile[key.id] : await cache.read(key)
        try Task.checkCancellation()
        guard epoch == initial else { throw CancellationError() }
        var cachedValue: Value?
        if let entry = old {
            let elapsed = now().timeIntervalSince(entry.storedAt)
            let uptimeDelta = entry.metadata["system-uptime"].flatMap(Double.init).map {
                ProcessInfo.processInfo.systemUptime - $0
            } ?? 0
            // A rollback must not renew an expired snapshot, even if it still predates wall time.
            if elapsed >= 0, elapsed + 5 >= uptimeDelta { cachedValue = try? decode(entry.data) }
            if cachedValue == nil {
                await discard(key)
                old = nil
            }
        }
        let lifetime = old.flatMap { DiscoveryLifetime($0, policy: policy) }
        if let cachedValue, let lifetime, Self.intent != .refresh {
            if now() < lifetime.freshUntil {
                onCache?(nil)
                return cachedValue
            }
            if Self.intent == .localOnly, now() < lifetime.fallbackUntil {
                onCache?(lifetime.validatedAt)
                return cachedValue
            }
            if now() < lifetime.previewUntil, let preview = Self.preview {
                preview(cachedValue, lifetime.validatedAt)
            }
        }
        guard Self.intent != .localOnly else { throw URLError(.notConnectedToInternet) }
        if let deadline = cooldown[key.id], deadline > now() { throw DestinationAPIError.http(429, nil) }
        guard initial == epoch else { throw CancellationError() }
        let previous = old
        let outbound = request
        do {
            let bytes = try await join(key.id) {
                try await self.fetch(outbound, key: key, generation: generation, policy: policy,
                                     previous: previous, lifetime: lifetime) { _ = try decode($0) }
            }
            try Task.checkCancellation()
            guard initial == epoch else { throw CancellationError() }
            onCache?(nil)
            if let cachedValue, old?.data == bytes { return cachedValue }
            return try decode(bytes)
        } catch {
            try Task.checkCancellation()
            guard initial == epoch, let cachedValue, let lifetime, onCache != nil,
                  now() < lifetime.fallbackUntil, Self.canFallback(error) else { throw error }
            onCache?(lifetime.validatedAt)
            return cachedValue
        }
    }

    private static func canFallback(_ error: Error) -> Bool {
        if case DestinationAPIError.http(let code, _) = error { return [500,502,503,504].contains(code) }
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut,.notConnectedToInternet,.networkConnectionLost,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed].contains(code)
    }

    private func discard(_ key: HikingCacheKey) async {
        volatile[key.id] = nil
        await cache.remove(key)
    }

    private func fetch(_ original: URLRequest, key: HikingCacheKey, generation: UInt64, policy: DiscoveryPolicy,
                       previous: HikingCacheEntry?, lifetime: DiscoveryLifetime?, validate: (Data) throws -> Void) async throws -> Data {
        var request = original
        if let lifetime {
            if let tag = lifetime.headers["etag"] { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
            else if let modified = lifetime.headers["last-modified"] { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        }
        for attempt in 0...1 {
            try Task.checkCancellation()
            await cache.networkRequest()
            let (body, raw) = try await transport(request)
            try Task.checkCancellation()
            guard generation == (await cache.generation(for: key)) else { throw CancellationError() }
            guard let response = raw as? HTTPURLResponse, response.url == original.url else { throw DestinationAPIError.response }
            let data: Data
            var headers = DiscoveryLifetime.metadata(response)
            switch response.statusCode {
            case 200:
                try validate(body)
                data = body
            case 304:
                let conditional = request.value(forHTTPHeaderField: "If-None-Match") != nil ||
                    request.value(forHTTPHeaderField: "If-Modified-Since") != nil
                let latest = policy.memoryOnly ? volatile[key.id] : await cache.read(key)
                try Task.checkCancellation()
                guard generation == (await cache.generation(for: key)) else { throw CancellationError() }
                headers = DiscoveryLifetime.metadata(response, merging: lifetime?.headers ?? [:])
                guard conditional, let previous, let latest, previous.storedAt == latest.storedAt,
                      latest.data == previous.data, headers["etag"] == lifetime?.headers["etag"],
                      headers["vary"] == lifetime?.headers["vary"], response.value(forHTTPHeaderField: "Set-Cookie") == nil,
                      DiscoveryLifetime(HikingCacheEntry(data: latest.data, storedAt: .now, metadata: headers), policy: policy) != nil
                else {
                    await discard(key)
                    guard attempt == 0 else { throw DestinationAPIError.response }
                    await cache.repaired()
                    request = original
                    continue
                }
                data = latest.data
                await cache.validated()
            case 401,403,404,410:
                await discard(key)
                throw DestinationAPIError.http(response.statusCode, nil)
            case 503 where (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["msg"] as? String == "CATALOG_AUTHORITY_UNAVAILABLE":
                await discard(key)
                let delay = RetryAfterParser.parseSeconds(from: response.value(forHTTPHeaderField: "Retry-After"), now: now()) ?? 5
                cooldown[key.id] = now().addingTimeInterval(max(1,delay))
                throw DestinationAPIError.response
            case 429:
                let wait = RetryAfterParser.parseSeconds(from: response.value(forHTTPHeaderField: "Retry-After"), now: now()) ?? 30
                cooldown = cooldown.filter { $0.value > now() }
                cooldown[key.id] = now().addingTimeInterval(wait.isFinite ? max(1,wait) : 30)
                throw DestinationAPIError.http(429, nil)
            default:
                throw DestinationAPIError.http(response.statusCode, nil)
            }
            try Task.checkCancellation()
            headers["system-uptime"] = String(ProcessInfo.processInfo.systemUptime)
            if policy.memoryOnly, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let payload = json["data"] as? [String: Any], (payload["items"] as? [Any])?.isEmpty == true,
               (payload["destinations"] as? [Any])?.isEmpty != false {
                headers["empty-search"] = "1"
            }
            let entry = HikingCacheEntry(data: data, storedAt: now(), metadata: headers)
            if data.count > 3 * 1024 * 1024 || response.value(forHTTPHeaderField: "Set-Cookie") != nil ||
                DiscoveryLifetime(entry, policy: policy) == nil {
                await discard(key)
            } else if policy.memoryOnly {
                if volatile.count >= 12 || volatile.values.reduce(0, { $0 + $1.data.count }) + data.count > 4_000_000 {
                    volatile.removeAll()
                }
                volatile[key.id] = entry
            } else if !(await cache.store(data, for: key, generation: generation, metadata: headers, storedAt: entry.storedAt)) {
                try Task.checkCancellation()
                guard generation == (await cache.generation(for: key)) else { throw CancellationError() }
                await discard(key)
            }
            return data
        }
        throw DestinationAPIError.response
    }

    private func join(_ key: String, work: @escaping @MainActor () async throws -> Data) async throws -> Data {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let flight = active[key] {
                    flight.subscribers[id] = continuation
                    Task { await cache.merged() }
                    return
                }
                let flight = Flight()
                active[key] = flight
                flight.subscribers[id] = continuation
                flight.task = Task {
                    let result: Result<Data, Error>
                    do { result = .success(try await work()) } catch { result = .failure(error) }
                    guard active[key] === flight else { return }
                    active[key] = nil
                    for listener in flight.subscribers.values { listener.resume(with: result) }
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard let flight = self.active[key], let listener = flight.subscribers.removeValue(forKey: id) else { return }
                listener.resume(throwing: CancellationError())
                if flight.subscribers.isEmpty {
                    self.active[key] = nil
                    flight.task?.cancel()
                }
            }
        }
    }
}
