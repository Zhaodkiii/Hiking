import UIKit
import Network

/// Reserve the worst case before requesting a signed link. Cancellation does not refund
/// bandwidth that may have already been consumed. Use uptime so changing the clock cannot refill it.
nonisolated struct HikingPrefetchBudget {
    let limit: Int
    private var reservations: [(time: TimeInterval, bytes: Int)] = []

    init(limit: Int = HikingCacheConfiguration.imagePrefetchBudget) { self.limit = limit }

    mutating func reserve(_ bytes: Int, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        reservations.removeAll { now - $0.time >= 300 }
        guard bytes > 0, bytes <= limit - reservations.reduce(0, { $0 + $1.bytes }) else { return false }
        reservations.append((now, bytes))
        return true
    }
}

/// Subscribers are independent. Cancelling the last cell cancels an in-flight signed URL request too.
@MainActor
final class HikingImageFlights<Key: Hashable & Sendable, Value: Sendable> {
    private struct Job {
        let token = UUID()
        var subscribers: [UUID: CheckedContinuation<Value, Error>] = [:]
        var task: Task<Void, Never>?
    }
    private var jobs: [Key: Job] = [:]
    private(set) var joined = 0

    func value(for key: Key, load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        let result: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if jobs[key] != nil {
                    joined += 1
                    jobs[key]?.subscribers[id] = continuation
                    return
                }
                var job = Job()
                let token = job.token
                job.subscribers[id] = continuation
                job.task = Task {
                    let result: Result<Value, Error>
                    do { try Task.checkCancellation(); result = .success(try await load()) }
                    catch { result = .failure(error) }
                    guard self.jobs[key]?.token == token, let old = self.jobs.removeValue(forKey: key) else { return }
                    for client in old.subscribers.values { client.resume(with: result) }
                }
                jobs[key] = job
            }
        } onCancel: {
            Task { @MainActor in
                self.jobs[key]?.subscribers.removeValue(forKey: id)?.resume(throwing: CancellationError())
                if self.jobs[key]?.subscribers.isEmpty == true { self.jobs.removeValue(forKey: key)?.task?.cancel() }
            }
        }
        try Task.checkCancellation()
        return result
    }

    func cancelAll() {
        let active = jobs
        jobs.removeAll()
        for job in active.values {
            job.task?.cancel()
            for client in job.subscribers.values { client.resume(throwing: CancellationError()) }
        }
    }
}

@MainActor
final class HikingImagePipeline {
    static let shared = HikingImagePipeline()
    var isRecording: () -> Bool = { true }
    struct Metrics {
        var memoryHits = 0
        var localSourceHits = 0
        var diskHits = 0
        var originReads = 0
        var responseBytes = 0
        var validatorsMatched = 0
        var prefetchedBytes = 0
        var reusedPrefetchBytes = 0
        var requestsMerged = 0
    }
    private var counters = Metrics()
    private var prefetchBudget = HikingPrefetchBudget()
    private var prefetched: [String: Int] = [:]
    var metrics: Metrics {
        var value = counters
        value.requestsMerged = downloads.joined + images.joined
        return value
    }
    private let disk: HikingCache
    private let paths = NWPathMonitor()
    private var prefetch: Task<Void, Never>?
    private var observers = [NSObjectProtocol]()
    private var epoch = UUID()

    struct Payload {
        let data: Data
        let reuseUntil: Date
    }

    struct Resource {
        let key: HikingCacheKey
        let limit: Int
        let lifetime: TimeInterval
        let persist: Bool
        var immutable = false
        // Domain-owned, authorized bytes only. nil = miss, throw = access denied or cancelled.
        var localBytes: (@MainActor () async throws -> Data?)? = nil
        let fetch: @MainActor (_ tag: String?) async throws -> (HikingImageTransfer.Response, String?)
    }

    private nonisolated struct DecodeKey: Hashable, Sendable {
        let source: HikingCacheKey
        let pixels: Int
    }
    private final class Frame {
        let image: UIImage
        let until: Date
        init(_ image: UIImage, until: Date) { self.image = image; self.until = until }
    }

    private let decoded = NSCache<WrappedKey, Frame>()
    private nonisolated final class WrappedKey: NSObject {
        let key: DecodeKey
        init(_ key: DecodeKey) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? WrappedKey)?.key == key }
    }
    private let downloads = HikingImageFlights<HikingCacheKey, Payload>()
    private let images = HikingImageFlights<DecodeKey, UIImage>()

    init(disk: HikingCache = .shared) {
        self.disk = disk
        decoded.totalCostLimit = HikingCacheConfiguration.decodedImageLimit
        if HikingCacheConfiguration.imagePrefetchEnabled {
            paths.pathUpdateHandler = { [weak self] _ in
                Task { @MainActor in
                    if self?.canPrefetch == false { self?.stopPrefetch() }
                }
            }
            paths.start(queue: DispatchQueue(label: "hiking.image.network"))
        }
        for name in [UIApplication.didEnterBackgroundNotification, ProcessInfo.thermalStateDidChangeNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopPrefetch() }
            })
        }
        for name in [Notification.Name.hikingCacheDidClear, .hikingRouteAccessRevoked, UIApplication.didReceiveMemoryWarningNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clear() }
            })
        }
    }

    isolated deinit {
        paths.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func clear() {
        epoch = UUID()
        prefetched.removeAll()
        decoded.removeAllObjects()
        downloads.cancelAll()
        images.cancelAll()
        prefetch?.cancel()
    }

    /// One neighboring thumbnail, never a signed URL response or full resolution gallery.
    func prefetchThumbnail(_ resource: Resource) {
        prefetch?.cancel()
        guard HikingDiscoveryReader.intent != .localOnly, HikingCacheConfiguration.imagePrefetchEnabled, canPrefetch else { return }
        prefetch = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled, self.canPrefetch else { return }
            _ = try? await self.load(resource, prefetch: true)
        }
    }

    private var activeTransfers = 0
    private var waiting = [(UUID, CheckedContinuation<Bool, Never>)]()

    private func acquireSlot() async throws {
        if activeTransfers < 4 { activeTransfers += 1; return }
        let id = UUID()
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in
                if let i = self.waiting.firstIndex(where: { $0.0 == id }) {
                    self.waiting.remove(at: i).1.resume(returning: false)
                }
            }
        }
        if !accepted { throw CancellationError() }
    }

    private func releaseSlot() {
        if waiting.isEmpty { activeTransfers -= 1 }
        else { waiting.removeFirst().1.resume(returning: true) }
    }

    private var canPrefetch: Bool {
        let path = paths.currentPath
        return UIApplication.shared.applicationState == .active && !isRecording()
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState == .nominal
            && path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained
    }

    func stopPrefetch() { prefetch?.cancel() }

    func image(_ resource: Resource, pixels: Int) async throws -> UIImage {
        if HikingDiscoveryReader.intent == .localOnly {
            guard let image = await localImage(resource, pixels: pixels) else { throw URLError(.notConnectedToInternet) }
            return image
        }
        let stamp = epoch
        let key = DecodeKey(source: resource.key, pixels: pixels)
        let wrapped = WrappedKey(key)
        if let frame = decoded.object(forKey: wrapped), frame.until > Date() {
            counters.memoryHits += 1
            return frame.image
        }
        let result = try await images.value(for: key) { [self] in
            let payload = try await load(resource)
            guard let image = await HikingImageDecoder.shared.image(payload.data, pixels: pixels),
                  let cg = image.cgImage else { throw URLError(.cannotDecodeContentData) }
            try Task.checkCancellation()
            guard stamp == epoch else { throw CancellationError() }
            if payload.reuseUntil > Date() {
                decoded.setObject(Frame(image, until: payload.reuseUntil), forKey: wrapped, cost: cg.bytesPerRow * cg.height)
            }
            return image
        }
        guard stamp == epoch else { throw CancellationError() }
        return result
    }

    func bytes(_ resource: Resource) async throws -> Data {
        if HikingDiscoveryReader.intent == .localOnly { return try await cachedBytes(resource) }
        return try await load(resource).data
    }

    func memoryImage(_ resource: Resource, pixels: Int) -> UIImage? {
        let wrapped = WrappedKey(DecodeKey(source: resource.key, pixels: pixels))
        guard let frame = decoded.object(forKey: wrapped), frame.until > Date() else { return nil }
        counters.memoryHits += 1
        return frame.image
    }

    /// Warm only immutable published thumbnails already available locally.
    func warmCachedThumbnail(_ resource: Resource, pixels: Int) async {
        let stamp = epoch
        guard !Task.isCancelled, resource.immutable, memoryImage(resource, pixels: pixels) == nil,
              let data = try? await cachedBytes(resource), !Task.isCancelled, stamp == epoch,
              let image = await HikingImageDecoder.shared.image(data, pixels: pixels),
              let cg = image.cgImage, !Task.isCancelled, stamp == epoch else { return }
        let key = WrappedKey(DecodeKey(source: resource.key, pixels: pixels))
        decoded.setObject(Frame(image, until: .distantFuture), forKey: key, cost: cg.bytesPerRow * cg.height)
    }

    func localImage(_ resource: Resource, pixels: Int) async -> UIImage? {
        if let frame = memoryImage(resource, pixels: pixels) { return frame }
        guard let data = try? await cachedBytes(resource) else { return nil }
        return await HikingImageDecoder.shared.image(data, pixels: pixels)
    }

    private func localSource(_ resource: Resource) async throws -> Data? {
        guard HikingCacheConfiguration.uploadReuseEnabled, let resolve = resource.localBytes else { return nil }
        let stamp = epoch
        try Task.checkCancellation()
        let bytes = try await resolve()
        try Task.checkCancellation()
        guard stamp == epoch else { throw CancellationError() }
        guard let bytes, bytes.count <= resource.limit,
              (try? await HikingImageDecoder.shared.validate(bytes)) != nil else { return nil }
        try Task.checkCancellation()
        guard stamp == epoch else { throw CancellationError() }
        counters.localSourceHits += 1
        return bytes
    }

    func cachedBytes(_ resource: Resource) async throws -> Data {
        let stamp = epoch
        if let bytes = try await localSource(resource) { return bytes }
        guard resource.persist, let entry = await disk.read(resource.key), entry.data.count <= resource.limit,
              let until = entry.metadata["until"].flatMap(TimeInterval.init), resource.immutable || until > Date().timeIntervalSince1970,
              let digest = entry.metadata["digest"], entry.storedAt <= Date() else { throw URLError(.resourceUnavailable) }
        _ = try await HikingImageDecoder.shared.validate(entry.data, expectedDigest: digest)
        guard epoch == stamp else { throw CancellationError() }
        return entry.data
    }

    private func load(_ resource: Resource, prefetch: Bool = false) async throws -> Payload {
        let stamp = epoch
        let value = try await downloads.value(for: resource.key) { [self] in
            try await retrieve(resource, prefetch: prefetch)
        }
        guard epoch == stamp else { throw CancellationError() }
        if !prefetch, let count = prefetched.removeValue(forKey: resource.key.id) {
            counters.reusedPrefetchBytes += count
        }
        return value
    }

    private func retrieve(_ resource: Resource, prefetch: Bool) async throws -> Payload {
        if let bytes = try await localSource(resource) {
            // Never put a local presentation copy into the HTTP validator store.
            return Payload(data: bytes, reuseUntil: Date().addingTimeInterval(resource.lifetime))
        }
        let key = resource.key
        let generation = await disk.generation(for: key)
        var old: HikingCacheEntry?
        if resource.persist, let entry = await disk.read(key), let digest = entry.metadata["digest"],
           let until = entry.metadata["until"].flatMap(TimeInterval.init), entry.data.count <= resource.limit,
           entry.storedAt <= Date(),
           (try? await HikingImageDecoder.shared.validate(entry.data, expectedDigest: digest)) != nil {
            let deadline = Date(timeIntervalSince1970: until)
            if resource.immutable || deadline > Date() {
                counters.diskHits += 1
                return Payload(data: entry.data, reuseUntil: resource.immutable ? .distantFuture : deadline)
            }
            old = entry
        }
        try Task.checkCancellation()
        if prefetch && (!canPrefetch || activeTransfers >= 4 || !prefetchBudget.reserve(resource.limit)) { throw CancellationError() }
        try await acquireSlot()
        defer { releaseSlot() }
        try Task.checkCancellation()
        prefetched[key.id] = nil
        let tag = old?.metadata["tag"]
        counters.originReads += 1
        await disk.networkRequest()
        try Task.checkCancellation()
        var (response, digest) = try await resource.fetch(tag)
        if response.http.statusCode == 304,
           tag == nil || response.http.value(forHTTPHeaderField: "ETag").map({ $0 != tag }) == true {
            try Task.checkCancellation()
            counters.originReads += 1
            await disk.repaired()
            await disk.networkRequest()
            (response, digest) = try await resource.fetch(nil)
            if response.http.statusCode == 304 { throw URLError(.badServerResponse) }
        }
        counters.responseBytes += response.bytes.count
        try Task.checkCancellation()
        let http = response.http
        let bytes: Data
        if http.statusCode == 304, let old, let tag, http.value(forHTTPHeaderField: "ETag").map({ $0 == tag }) ?? true {
            counters.validatorsMatched += 1
            await disk.validated()
            bytes = old.data
        } else {
            guard http.statusCode == 200, response.bytes.count <= resource.limit else {
                if [401,403,404,410].contains(http.statusCode), resource.persist { await disk.remove(key) }
                throw URLError(.badServerResponse)
            }
            bytes = response.bytes
        }
        let checksum = try await HikingImageDecoder.shared.validate(bytes, expectedDigest: digest, mime: http.mimeType)
        try Task.checkCancellation()
        let priorControl = http.statusCode == 304 ? old?.metadata["control"] : nil
        let control = http.value(forHTTPHeaderField: "Cache-Control") ?? priorControl ?? ""
        let lifetime = Self.ttl(http, control: control, limit: resource.lifetime)
        let until = Date().addingTimeInterval(lifetime)
        if resource.persist {
            if lifetime > 0 {
                var metadata = ["until": String(until.timeIntervalSince1970), "digest": checksum, "control": control]
                metadata["tag"] = http.value(forHTTPHeaderField: "ETag") ?? (http.statusCode == 304 ? tag : nil)
                try Task.checkCancellation()
                if await disk.store(bytes, for: key, generation: generation, metadata: metadata), prefetch {
                    counters.prefetchedBytes += bytes.count
                    if prefetched.count >= 128 { prefetched.removeAll() }
                    prefetched[key.id] = bytes.count
                }
            } else if old != nil { await disk.remove(key) }
        }
        return Payload(data: bytes, reuseUntil: until)
    }

    static func ttl(_ response: HTTPURLResponse, control: String, limit: TimeInterval) -> TimeInterval {
        let policy = control.lowercased()
        guard !policy.contains("no-store"), !policy.contains("no-cache"), !policy.contains("private"),
              response.value(forHTTPHeaderField: "Set-Cookie") == nil,
              response.value(forHTTPHeaderField: "Vary") == nil else { return 0 }
        var ttl = limit
        for directive in policy.split(separator: ",") {
            let pair = directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.first == "max-age" {
                guard pair.count == 2, let seconds = TimeInterval(pair[1]), seconds.isFinite else { return 0 }
                ttl = min(ttl, seconds)
            }
        }
        if !policy.contains("max-age"), response.value(forHTTPHeaderField: "Expires") != nil { return 0 }
        var age = TimeInterval(response.value(forHTTPHeaderField: "Age") ?? "0") ?? ttl
        if let raw = response.value(forHTTPHeaderField: "Date") {
            guard let date = httpDate.date(from: raw) else { return 0 }
            age = max(age, -date.timeIntervalSinceNow)
        }
        return max(0, ttl - max(age, 0))
    }

    private static let httpDate: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format
    }()

    static func external(_ url: URL, publicPhoto: Bool) -> Resource {
        let category = publicPhoto ? "destination" : "avatar"
        let persistent = publicPhoto && url.query == nil && url.fragment == nil && url.user == nil && url.password == nil
        let identity = HikingImageDecoder.digest(Data(url.absoluteString.utf8))
        let key = HikingCacheKey(.image, scope: persistent ? "public" : "memory",
                                 parts: [AppEnvironment.current.apiBaseURL.absoluteString, category, identity])
        let limit = publicPhoto ? 16_000_000 : 2_097_152
        return Resource(key: key, limit: limit, lifetime: persistent ? 86_400 : 300, persist: persistent) { tag in
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue(tag, forHTTPHeaderField: "If-None-Match")
            return (try await HikingImageTransfer.get(request, limit: limit), nil)
        }
    }
}
