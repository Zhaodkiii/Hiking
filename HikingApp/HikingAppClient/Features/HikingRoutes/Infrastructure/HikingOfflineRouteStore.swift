import Combine
import CryptoKit
import Foundation
import Network

@MainActor
final class HikingOfflineRouteStore: ObservableObject {
    static let shared = HikingOfflineRouteStore()

    struct Prepared {
        let manifest: HikingOfflineManifest
        let bytes: Data
        var verifiedBytes = 0
        var missingCount = 0
        var largestTransfer = 0
        var bytesToTransfer: Int { max(0, downloadBytes - verifiedBytes) }
        var peak: Int64 { Int64(bytesToTransfer + largestTransfer + bytes.count + 1_000_000) }
        var downloadBytes: Int { manifest.requiredFiles.reduce(0, { $0 + $1.size }) }
    }

    struct Progress {
        let bytes: Int
        let total: Int

        var fraction: Double { total > 0 ? Double(bytes) / Double(total) : 0 }
    }

    private struct Job: Hashable {
        let server: URL
        let key: HikingOfflineRouteKey
    }

    @Published private var active: [Job: Progress] = [:]
    @Published private var storeRevision = 0

    private let workspace: URL
    private let transfer: URLSession
    private let blockSize = HikingOfflinePolicy.blockSize
    private let defaults: UserDefaults?
    private let cache: HikingCache?
    private var localDenials = Set<String>()
    private var pauseRequested = Set<Job>()
    private var reserved: [Job: Int64] = [:]
    private var wifiOnly = Set<Job>()
    private var waitingForWiFi: [Job: (HikingPublishedRoute, DestinationAPI)] = [:]
    private var monitor: NWPathMonitor?
    private var wakeToken = UUID()
    private var pendingWake: [Job: UUID] = [:]
    weak var recording: HikingRecordingSession?
    @Published private(set) var issues: [HikingOfflineRouteKey: String] = [:]
    @Published private(set) var damaged = Set<HikingOfflineRouteKey>()

    func storageBytes(server: URL) async -> Int64 {
        let directory = serverDirectory(server)
        guard HikingOfflinePolicy.owned(directory, by: workspace) else { return 0 }
        return await Task.detached(priority: .utility) { HikingOfflinePolicy.bytes(in: directory) }.value
    }

    func isInUse(_ key: HikingOfflineRouteKey) -> Bool {
        recording?.publishedReference.flatMap { UUID(uuidString: $0.versionId) } == key.versionID
    }

    func installedIdentifiers(server: URL) async -> [HikingOfflineRouteKey] {
        let directory = serverDirectory(server)
        guard HikingOfflinePolicy.owned(directory, by: workspace) else { return [] }
        var installed: [HikingOfflineRouteKey] = []
        for group in children(directory) where HikingOfflinePolicy.owned(group, by: workspace) {
            for folder in children(group) where folder.pathExtension != "partial" {
                guard !Task.isCancelled else { return [] }
                if let package = try? index(at: folder, includeBlocked: true) {
                    installed.append(package.id)
                }
                await Task.yield()
            }
        }
        return installed
    }

    func block(routeID: UUID, server: URL) {
        setBlocked(HikingRouteAccess.key(routeID: routeID, namespace: HikingRouteAccess.namespace(server)),
                   blocked: true, server: server) { $0.routeID == routeID }
    }

    func unblock(routeID: UUID, server: URL) {
        setBlocked(HikingRouteAccess.key(routeID: routeID, namespace: HikingRouteAccess.namespace(server)),
                   blocked: false, server: server) { $0.routeID == routeID }
    }

    func block(versionID: UUID, server: URL) {
        setBlocked(HikingRouteAccess.key(versionID: versionID, namespace: HikingRouteAccess.namespace(server)),
                   blocked: true, server: server) { $0.versionID == versionID }
    }

    func unblock(versionID: UUID, server: URL) {
        setBlocked(HikingRouteAccess.key(versionID: versionID, namespace: HikingRouteAccess.namespace(server)),
                   blocked: false, server: server) { $0.versionID == versionID }
    }

    private func setBlocked(_ key: String, blocked: Bool, server: URL, matches: (HikingOfflineRouteKey) -> Bool) {
        guard blocked != (localDenials.contains(key) || defaults?.bool(forKey: key) == true) else { return }
        if blocked {
            localDenials.insert(key)
            defaults?.set(true, forKey: key)
            for job in active.keys where job.server == server && matches(job.key) { pauseRequested.insert(job) }
            waitingForWiFi = waitingForWiFi.filter { $0.key.server != server || !matches($0.key.key) }
        } else {
            localDenials.remove(key)
            defaults?.removeObject(forKey: key)
        }
        storeRevision += 1
    }

    private func denied(_ id: HikingOfflineRouteKey, namespace: String) -> Bool {
        [HikingRouteAccess.key(routeID: id.routeID, namespace: namespace),
         HikingRouteAccess.key(versionID: id.versionID, namespace: namespace)].contains {
            localDenials.contains($0) || defaults?.bool(forKey: $0) == true
        }
    }

    private func check(_ job: Job) throws {
        try Task.checkCancellation()
        guard !denied(job.key, namespace: HikingRouteAccess.namespace(job.server)) else {
            throw HikingOfflineRouteError.unavailable
        }
        if pauseRequested.contains(job) { throw HikingOfflineRouteError.paused }
    }

    func pause(_ route: HikingPublishedRoute, server: URL) {
        guard let key = HikingOfflineRouteKey(route: route) else { return }
        let job = Job(server: server, key: key)
        pendingWake[job] = nil
        waitingForWiFi.removeValue(forKey: job)
        if active[job] != nil { pauseRequested.insert(job) }
        issues[key] = HikingOfflineRouteError.paused.localizedDescription
    }

    func isWaiting(_ route: HikingPublishedRoute, server: URL) -> Bool {
        guard let key = HikingOfflineRouteKey(route: route) else { return false }
        return waitingForWiFi[Job(server: server, key: key)] != nil
    }

    private func resumeOnWiFi(_ route: HikingPublishedRoute, api: DestinationAPI, job: Job) {
        waitingForWiFi[job] = (route, api)
        issues[job.key] = L10n.ui("已暂停，连接 Wi-Fi 后继续。")
        guard monitor == nil else { return }
        let watcher = NWPathMonitor()
        let token = UUID()
        wakeToken = token
        monitor = watcher
        watcher.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied, !path.isExpensive, !path.isConstrained,
                  path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.wakeToken == token else { return }
                self.wakeToken = UUID()
                self.monitor?.cancel()
                self.monitor = nil
                for (candidate, pair) in self.waitingForWiFi {
                    guard self.active[candidate] == nil, self.pendingWake[candidate] == nil,
                          self.waitingForWiFi[candidate] != nil else { continue }
                    self.pendingWake[candidate] = token
                    defer { if self.pendingWake[candidate] == token { self.pendingWake[candidate] = nil } }
                    do {
                        let value = try await self.prepare(pair.0, api: pair.1, allowCellular: false)
                        guard self.pendingWake[candidate] == token,
                              self.waitingForWiFi.removeValue(forKey: candidate) != nil else { continue }
                        self.pendingWake[candidate] = nil
                        try await self.download(value, api: pair.1, allowCellular: false, autoResume: false)
                    } catch {
                        if self.pendingWake[candidate] == token,
                           self.waitingForWiFi.removeValue(forKey: candidate) != nil {
                            self.issues[candidate.key] = error.localizedDescription
                        }
                    }
                }
            }
        }
        watcher.start(queue: DispatchQueue(label: "hiking.offline.resume"))
    }

    private func restrict(_ request: inout URLRequest, job: Job) {
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if wifiOnly.contains(job) {
            request.allowsCellularAccess = false
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = false
        }
    }

    init(workspace: URL? = nil, transfer: URLSession? = nil, defaults: UserDefaults? = nil,
         cache: HikingCache? = nil) {
        self.cache = cache ?? (workspace == nil ? HikingCache.shared : nil)
        self.defaults = defaults ?? (workspace == nil ? .standard : nil)
        self.workspace = workspace ?? HikingFiles.root.appending(path: "Public/OfflineRoutes", directoryHint: .isDirectory)
        self.transfer = transfer ?? HikingOSSFiles.makeTransferSession()
    }

    func progress(for route: HikingPublishedRoute, server: URL) -> Progress? {
        HikingOfflineRouteKey(route: route).flatMap { active[Job(server: server, key: $0)] }
    }

    func publicBytes(route: HikingPublishedRoute, server: URL, id: UUID,
                     size: Int, digest: String) async throws -> Data? {
        guard HikingCacheConfiguration.uploadReuseEnabled, let key = HikingOfflineRouteKey(route: route),
              (1...16_000_000).contains(size) else { return nil }
        let namespace = HikingRouteAccess.namespace(server)
        guard !denied(key, namespace: namespace) else { throw CancellationError() }
        let folder = directory(key, server: server)
        let url = fileURL(id, in: folder)
        let root = workspace
        let data = await Task.detached(priority: .utility) { () -> Data? in
            guard HikingOfflinePolicy.owned(url, by: root),
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path),
                  let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, info.fileSize == size,
                  let bytes = try? Data(contentsOf: url),
                  HikingUploadReuse.matches(bytes, sha256: digest, byteCount: size) else { return nil }
            return bytes
        }.value
        try Task.checkCancellation()
        guard !denied(key, namespace: namespace) else { throw CancellationError() }
        return data
    }

    func downloaded(_ route: HikingPublishedRoute, server: URL) -> HikingDownloadedRoute? {
        guard let key = HikingOfflineRouteKey(route: route) else { return nil }
        return try? index(at: directory(key, server: server))
    }

    func packages(server: URL) -> [HikingDownloadedRoute] {
        let scope = serverDirectory(server)
        guard HikingOfflinePolicy.owned(scope, by: workspace) else { return [] }
        let routeDirectories = children(scope).filter { HikingOfflinePolicy.owned($0, by: workspace) }
        return routeDirectories.flatMap(children)
            .filter { $0.pathExtension != "partial" }
            .compactMap { try? index(at: $0) }
            .sorted { $0.downloadedAt > $1.downloadedAt }
    }

    func remove(_ package: HikingDownloadedRoute) throws {
        try checkOwnership(package)
        guard !isInUse(package.id) else { throw HikingOfflineRouteError.inUse }
        guard !active.keys.contains(where: { $0.key == package.id }) else { throw HikingOfflineRouteError.busy }
        guard !(try FileManager.default.contentsOfDirectory(atPath: package.directory.path)).contains("basemap.mbtiles")
        else { throw HikingOfflineRouteError.hasBaseMap }
        let current = try index(at: package.directory)
        guard current.downloadedAt == package.downloadedAt else { throw HikingOfflineRouteError.busy }
        try checkInventory(at: package.directory, key: package.id)
        try FileManager.default.removeItem(at: package.directory)
        damaged.remove(package.id)
        storeRevision += 1
    }

    /// Reject unknown files before a recursive delete or atomic replacement, including hidden files.
    /// A package may carry a user-owned map. The caller must explicitly preserve or detach it.
    private func checkInventory(at folder: URL, key: HikingOfflineRouteKey) throws {
        let manager = FileManager.default
        let manifestPath = folder.appendingPathComponent("manifest.json")
        guard HikingOfflinePolicy.owned(manifestPath, by: workspace),
              try fileSize(manifestPath) <= 24 * 1024 * 1024 else { throw HikingOfflineRouteError.unmanaged }
        let manifest = try Self.decode(Data(contentsOf: manifestPath), as: HikingOfflineManifest.self)
        try manifest.validate(for: key)
        let ids = Set(manifest.files.map { $0.id.uuidString })
        let partial = folder.pathExtension == "partial"
        for file in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard HikingOfflinePolicy.owned(file, by: workspace) else { throw HikingOfflineRouteError.unmanaged }
            if file.lastPathComponent == "files" {
                for item in try manager.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                    let name = item.lastPathComponent
                    let chunk = partial && ["bytes", "etag"].contains(item.pathExtension)
                        && ids.contains(item.deletingPathExtension().lastPathComponent)
                    guard ids.contains(name) || chunk,
                          try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                          try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
                    else { throw HikingOfflineRouteError.unmanaged }
                    if chunk, (try manager.attributesOfItem(atPath: item.path)[.referenceCount] as? NSNumber)?.intValue != 1 {
                        throw HikingOfflineRouteError.unmanaged
                    }
                }
            } else {
                guard ["manifest.json", "ready", "basemap.mbtiles"].contains(file.lastPathComponent),
                      try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { throw HikingOfflineRouteError.unmanaged }
            }
        }
    }

    private func checkOwnership(_ package: HikingDownloadedRoute) throws {
        let route = package.directory.deletingLastPathComponent()
        let scope = route.deletingLastPathComponent()
        guard scope.deletingLastPathComponent().standardizedFileURL.path == workspace.standardizedFileURL.path,
              HikingOfflineManifest.isDigest(scope.lastPathComponent),
              route.lastPathComponent == package.id.routeID.uuidString,
              package.directory.lastPathComponent == package.id.versionID.uuidString,
              HikingOfflinePolicy.owned(package.directory, by: workspace) else {
            throw HikingOfflineRouteError.incomplete
        }
        guard !denied(package.id, namespace: scope.lastPathComponent) else {
            throw HikingOfflineRouteError.unavailable
        }
    }

    func partials(server: URL) -> [HikingPublishedRoute] {
        let scope = serverDirectory(server)
        guard HikingOfflinePolicy.owned(scope, by: workspace) else { return [] }
        return children(scope).filter { HikingOfflinePolicy.owned($0, by: workspace) }
            .flatMap(children).compactMap { folder in
                let path = folder.appendingPathComponent("manifest.json")
                guard folder.pathExtension == "partial", HikingOfflinePolicy.owned(path, by: workspace), let size = try? fileSize(path),
                      size <= 24 * 1024 * 1024, let data = try? Data(contentsOf: path),
                      let manifest = try? Self.decode(data, as: HikingOfflineManifest.self),
                      let key = HikingOfflineRouteKey(route: manifest.route),
                      directory(key, server: server).appendingPathExtension("partial").path == folder.path,
                      !denied(key, namespace: scope.lastPathComponent),
                      (try? manifest.validate(for: key)) != nil else { return nil }
                return manifest.route
            }
    }

    func cancelPartial(_ route: HikingPublishedRoute, server: URL) throws {
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        let job = Job(server: server, key: key)
        guard active[job] == nil else { throw HikingOfflineRouteError.busy }
        let staging = directory(key, server: server).appendingPathExtension("partial")
        guard HikingOfflinePolicy.owned(staging, by: workspace),
              partials(server: server).contains(where: { HikingOfflineRouteKey(route: $0) == key }) else {
            throw HikingOfflineRouteError.incomplete
        }
        try checkInventory(at: staging, key: key)
        pendingWake[job] = nil
        waitingForWiFi.removeValue(forKey: job)
        try FileManager.default.removeItem(at: staging)
        issues.removeValue(forKey: key)
        storeRevision += 1
    }

    func prepare(_ route: HikingPublishedRoute, api: DestinationAPI, allowCellular: Bool = true) async throws -> Prepared {
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        try check(Job(server: api.baseURL, key: key))
        for attempt in 0...1 {
            let link = try await api.offlineManifest(routeID: route.id, version: key.versionNo)
            guard link.versionId == key.versionID, (1...24 * 1024 * 1024).contains(link.size),
                  HikingOfflineManifest.isDigest(link.sha256) else { throw HikingOfflineRouteError.manifest }
            do {
                var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                if !allowCellular {
                    request.allowsCellularAccess = false
                    request.allowsExpensiveNetworkAccess = false
                    request.allowsConstrainedNetworkAccess = false
                }
                let (temporary, response) = try await transfer.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporary) }
                try HikingOSSFiles.check(response)
                try await verifyTransfer(temporary, size: link.size, sha256: link.sha256)
                let bytes = try Data(contentsOf: temporary)
                let manifest = try Self.decode(bytes, as: HikingOfflineManifest.self)
                try manifest.validate(for: key)
                try check(Job(server: api.baseURL, key: key))
                return try await estimate(manifest, bytes: bytes, key: key, server: api.baseURL)
            } catch HikingOSSFileError.ossStatus(let status) where [401, 403].contains(status) && attempt == 0 {
                continue
            }
        }
        throw HikingOfflineRouteError.response
    }

    func estimate(_ manifest: HikingOfflineManifest, bytes: Data, key: HikingOfflineRouteKey, server: URL) async throws -> Prepared {
        let ready = directory(key, server: server)
        let partial = ready.appendingPathExtension("partial")
        let staged = partial.appendingPathComponent("manifest.json")
        let matches = HikingOfflinePolicy.owned(staged, by: workspace) && (try? fileSize(staged)) == bytes.count && (try? Data(contentsOf: staged)) == bytes
        var value = Prepared(manifest: manifest, bytes: bytes)
        for file in manifest.requiredFiles {
            try Task.checkCancellation()
            let target = fileURL(file.id, in: partial)
            var found = false
            for folder in (matches ? [partial, ready] : [ready]) {
                if (try? await verify(fileURL(file.id, in: folder), size: file.size, sha256: file.sha256)) != nil {
                    found = true
                    break
                }
            }
            if found {
                value.verifiedBytes += file.size
            } else {
                value.missingCount += 1
                value.largestTransfer = max(value.largestTransfer, file.size)
                if matches, file.size > blockSize, let bytes = try? fileSize(target.appendingPathExtension("bytes")) {
                    value.verifiedBytes += min(file.size, bytes) / blockSize * blockSize
                }
            }
        }
        return value
    }

    func download(_ prepared: Prepared, api: DestinationAPI, allowCellular: Bool = true, autoResume: Bool = true) async throws {
        guard let key = HikingOfflineRouteKey(route: prepared.manifest.route) else { throw HikingOfflineRouteError.manifest }
        let job = Job(server: api.baseURL, key: key)
        guard active[job] == nil else { return }
        guard active.count < 2 else { throw HikingOfflineRouteError.busy }
        try check(job)
        pendingWake[job] = nil
        waitingForWiFi.removeValue(forKey: job)
        issues.removeValue(forKey: key)
        active[job] = Progress(bytes: 0, total: prepared.downloadBytes)
        if !allowCellular { wifiOnly.insert(job) }
        defer {
            active.removeValue(forKey: job)
            wifiOnly.remove(job)
            pauseRequested.remove(job)
            reserved.removeValue(forKey: job)
            storeRevision += 1
        }
        do {
            try await perform(prepared, api: api, job: job)
            damaged.remove(key)
        } catch {
            if !allowCellular, let network = error as? URLError,
               (autoResume || network.code == .dataNotAllowed || network.networkUnavailableReason != nil),
               [.notConnectedToInternet, .dataNotAllowed, .networkConnectionLost, .internationalRoamingOff].contains(network.code),
               !pauseRequested.contains(job), !Task.isCancelled {
                resumeOnWiFi(prepared.manifest.route, api: api, job: job)
            } else {
                issues[key] = error.localizedDescription
            }
            throw error
        }
    }

    private func perform(_ prepared: Prepared, api: DestinationAPI, job: Job) async throws {
        let manifest = prepared.manifest
        let route = manifest.route
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        try manifest.validate(for: key)
        let ready = directory(key, server: api.baseURL)
        guard HikingOfflinePolicy.owned(ready, by: workspace) else { throw HikingOfflineRouteError.incomplete }
        if let package = try? index(at: ready) {
            do { _ = try await open(package); return }
            catch HikingOfflineRouteError.incomplete { /* Only a damaged package is repairable. */ }
        }
        try check(job)

        let staging = ready.appendingPathExtension("partial")
        let stagedManifest = staging.appendingPathComponent("manifest.json")
        guard HikingOfflinePolicy.owned(stagedManifest, by: workspace),
              HikingOfflinePolicy.owned(staging.appendingPathComponent("files"), by: workspace) else {
            throw HikingOfflineRouteError.incomplete
        }
        if FileManager.default.fileExists(atPath: staging.path) {
            let files = try FileManager.default.contentsOfDirectory(atPath: staging.path)
            if files.contains("manifest.json") {
                try checkInventory(at: staging, key: key)
                let size = try fileSize(stagedManifest)
                guard size <= 24 * 1024 * 1024 else { throw HikingOfflineRouteError.incomplete }
                if try Data(contentsOf: stagedManifest) != prepared.bytes {
                    try FileManager.default.removeItem(at: staging)
                }
            } else if !files.isEmpty { throw HikingOfflineRouteError.incomplete }
        }
        try makeDirectory(staging)
        try prepared.bytes.write(to: stagedManifest, options: .atomic)
        try makeDirectory(staging.appendingPathComponent("files"))

        let capacity = try staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let available = capacity.volumeAvailableCapacityForImportantUsage ?? capacity.volumeAvailableCapacity.map(Int64.init)
        try HikingOfflinePolicy.requireSpace(available: available, peak: prepared.peak, pending: reserved.values.reduce(0,+))
        reserved[job] = prepared.peak
        var completed = 0
        var missing: [HikingOfflineManifest.File] = []
        for file in manifest.requiredFiles {
            try check(job)
            let target = fileURL(file.id, in: staging)
            guard HikingOfflinePolicy.owned(target, by: workspace) else { throw HikingOfflineRouteError.incomplete }
            if (try? await verify(target, size: file.size, sha256: file.sha256)) == nil {
                let existing = fileURL(file.id, in: ready)
                if (try? await verify(existing, size: file.size, sha256: file.sha256)) != nil {
                    if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                    try FileManager.default.linkItem(at: existing, to: target)
                } else if HikingCacheConfiguration.uploadReuseEnabled,
                          file.role == "thumbnail", let cache,
                          let hit = await cache.read(route.publicImageKey(server: api.baseURL, file: file.id, large: false)),
                          hit.metadata["digest"] == file.sha256,
                          HikingUploadReuse.matches(hit.data, sha256: file.sha256, byteCount: file.size) {
                    try check(job)
                    let bytes = hit.data
                    try await Task.detached(priority: .utility) {
                        try bytes.write(to: target, options: .atomic)
                    }.value
                } else {
                    missing.append(file)
                    continue
                }
            }
            completed += file.size
        }
        active[job] = Progress(bytes: completed, total: prepared.downloadBytes)
        for start in stride(from: 0, to: missing.count, by: 24) {
            try check(job)
            let batch = missing[start..<min(start + 24, missing.count)]
            let links = try await api.offlineFileLinks(versionID: route.versionId, fileIDs: batch.map(\.id))
            var byID: [UUID: HikingOfflineFileLink] = [:]
            for link in links {
                guard byID.updateValue(link, forKey: link.fileId) == nil else {
                    throw HikingOfflineRouteError.response
                }
            }
            guard links.count == batch.count else { throw HikingOfflineRouteError.response }
            for file in batch {
                try check(job)
                guard let link = byID[file.id], link.size == file.size, link.sha256 == file.sha256 else {
                    throw HikingOfflineRouteError.response
                }
                let target = fileURL(file.id, in: staging)
                let previousBytes = completed
                try await download(file, link: link, route: route, to: target, api: api) { bytes in
                    self.active[job] = Progress(bytes: previousBytes + bytes, total: prepared.downloadBytes)
                }
                completed += file.size
                active[job] = Progress(bytes: completed, total: prepared.downloadBytes)
            }
        }
        try check(job)
        _ = try await content(at: staging, manifest: manifest)
        try check(job)
        // A layer imported by the user survives a same-version repair.
        if FileManager.default.fileExists(atPath: ready.path) {
            try checkInventory(at: ready, key: key)
        }
        try checkInventory(at: staging, key: key)
        let baseMap = ready.appendingPathComponent("basemap.mbtiles")
        if FileManager.default.fileExists(atPath: baseMap.path) {
            guard HikingOfflinePolicy.owned(baseMap, by: workspace) else { throw HikingOfflineRouteError.incomplete }
            let destination = staging.appendingPathComponent("basemap.mbtiles")
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.linkItem(at: baseMap, to: destination)
        }
        try Self.hash(prepared.bytes).write(to: staging.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
        if FileManager.default.fileExists(atPath: ready.path) {
            _ = try FileManager.default.replaceItemAt(ready, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: ready)
        }
        storeRevision += 1
    }

    func open(_ package: HikingDownloadedRoute) async throws -> HikingOfflineRouteContent {
        do {
            try checkOwnership(package)
            let manifest = try readManifest(at: package.directory)
            try manifest.validate(for: package.id)
            for file in manifest.requiredFiles {
                try await verify(package.file(file.id), size: file.size, sha256: file.sha256)
            }
            try checkOwnership(package)
            let value = try await content(at: package.directory, manifest: manifest)
            try checkOwnership(package)
            damaged.remove(package.id)
            return value
        } catch HikingOfflineRouteError.unavailable {
            throw HikingOfflineRouteError.unavailable
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw HikingOfflineRouteError.locked
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            damaged.insert(package.id)
            throw HikingOfflineRouteError.incomplete
        }
    }

    private func download(
        _ file: HikingOfflineManifest.File, link initialLink: HikingOfflineFileLink, route: HikingPublishedRoute,
        to target: URL, api: DestinationAPI,
        progress: (Int) -> Void
    ) async throws {
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        let job = Job(server: api.baseURL, key: key)
        let prefix = target.appendingPathExtension("bytes")
        let tagPath = target.appendingPathExtension("etag")
        guard HikingOfflinePolicy.owned(prefix, by: workspace), HikingOfflinePolicy.owned(tagPath, by: workspace) else {
            throw HikingOfflineRouteError.incomplete
        }
        if file.size <= blockSize {
            let (temporary, response, _) = try await fetch(file, using: initialLink, route: route, api: api, range: nil)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard response.statusCode == 200 else { throw HikingOfflineRouteError.response }
            try await verifyTransfer(temporary, size: file.size, sha256: file.sha256)
            try move(temporary, to: target)
            return
        }

        var cursor = (try? fileSize(prefix)) ?? 0
        if cursor > file.size || (cursor != file.size && cursor % blockSize != 0) {
            cursor = min(cursor, file.size - 1) / blockSize * blockSize
            let sink = try FileHandle(forWritingTo: prefix)
            defer { try? sink.close() }
            try sink.truncate(atOffset: UInt64(cursor))
        }
        var link = initialLink
        var tag = cursor > 0 ? HikingOfflinePolicy.strongTag(try? String(contentsOf: tagPath, encoding: .utf8)) : nil
        if cursor == 0 { try? FileManager.default.removeItem(at: tagPath) }
        progress(cursor)
        while cursor < file.size {
            try check(job)
            let end = min(cursor + blockSize, file.size) - 1
            let fetched: (URL, HTTPURLResponse, HikingOfflineFileLink)
            do {
                fetched = try await fetch(file, using: link, route: route, api: api, range: cursor...end, tag: tag)
            } catch HikingOfflineRouteError.range {
                try? FileManager.default.removeItem(at: prefix)
                try? FileManager.default.removeItem(at: tagPath)
                throw HikingOfflineRouteError.range
            }
            let (temporary, response, renewedLink) = fetched
            link = renewedLink
            defer { try? FileManager.default.removeItem(at: temporary) }
            if response.statusCode == 200 {
                try await verifyTransfer(temporary, size: file.size, sha256: file.sha256)
                try move(temporary, to: target)
                try? FileManager.default.removeItem(at: prefix)
                try? FileManager.default.removeItem(at: tagPath)
                return
            }
            try HikingOfflinePolicy.validateChunk(response, range: cursor...end, total: file.size,
                                                  length: try fileSize(temporary))
            if let received = HikingOfflinePolicy.strongTag(response.value(forHTTPHeaderField: "ETag")) {
                if let tag, received != tag {
                    try? FileManager.default.removeItem(at: prefix)
                    try? FileManager.default.removeItem(at: tagPath)
                    throw HikingOfflineRouteError.range
                }
                tag = received
                try received.write(to: tagPath, atomically: true, encoding: .utf8)
            }
            try append(temporary, to: prefix, startingAt: cursor)
            cursor = end + 1
            progress(cursor)
        }
        do {
            try await verify(prefix, size: file.size, sha256: file.sha256)
        } catch {
            if !Task.isCancelled { try? FileManager.default.removeItem(at: prefix) }
            throw error
        }
        try move(prefix, to: target)
        try? FileManager.default.removeItem(at: tagPath)
    }

    private func fetch(
        _ file: HikingOfflineManifest.File, using initialLink: HikingOfflineFileLink,
        route: HikingPublishedRoute, api: DestinationAPI, range: ClosedRange<Int>?, tag: String? = nil
    ) async throws -> (URL, HTTPURLResponse, HikingOfflineFileLink) {
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        let job = Job(server: api.baseURL, key: key)
        var link = initialLink
        for attempt in 0...1 {
            try check(job)
            var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
            restrict(&request, job: job)
            if let tag { request.setValue(tag, forHTTPHeaderField: "If-Match") }
            if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
            let (temp, response) = try await transfer.download(for: request)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                return (temp, http, link)
            }
            try? FileManager.default.removeItem(at: temp)
            if let http = response as? HTTPURLResponse, [412, 416].contains(http.statusCode) {
                throw HikingOfflineRouteError.range
            }
            if attempt == 0, let http = response as? HTTPURLResponse, [401, 403].contains(http.statusCode) {
                let links = try await api.offlineFileLinks(versionID: route.versionId, fileIDs: [file.id])
                guard links.count == 1, let refreshed = links.first, refreshed.fileId == file.id,
                      refreshed.size == file.size, refreshed.sha256 == file.sha256 else {
                    throw HikingOfflineRouteError.response
                }
                link = refreshed
                continue
            }
            throw HikingOfflineRouteError.response
        }
        throw HikingOfflineRouteError.response
    }

    private func content(at directory: URL, manifest: HikingOfflineManifest) async throws -> HikingOfflineRouteContent {
        guard let track = manifest.files.first(where: { $0.role == "track" }),
              let waypoints = manifest.files.first(where: { $0.role == "waypoints" }) else {
            throw HikingOfflineRouteError.manifest
        }
        let geometry = try await geometry(of: track, at: directory, manifest: manifest)
        let points = try Self.decode(Data(contentsOf: fileURL(waypoints.id, in: directory)), as: HikingOfflineWaypoints.self)
        try points.validate(manifest)
        var route = manifest.route.replacingGeometry(geometry)
        route.waypoints = points.waypoints
        route.photos = points.photos
        return HikingOfflineRouteContent(route: route, waypoints: points.waypoints,
                                         photos: route.publicAlbum)
    }

    private func geometry(of track: HikingOfflineManifest.File, at directory: URL,
                          manifest: HikingOfflineManifest) async throws -> HikingGeometry {
        let url = fileURL(track.id, in: directory)
        let scope = directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        let key = HikingCacheKey(.resource, scope: "public", parts: [
            scope, "public-route", manifest.routeId.uuidString, manifest.versionId.uuidString,
            track.fileId.uuidString, track.sha256, "WGS84-MultiLine-v1"
        ])
        guard let cache else { return try HikingRouteGeoJSON.read(url).geometry }
        let generation = await cache.generation(for: key)
        if directory.pathExtension != "partial", let entry = await cache.read(key),
           entry.metadata["source"] == track.sha256,
           entry.metadata["digest"] == Self.hash(entry.data),
           let geometry = try? JSONDecoder().decode(HikingGeometry.self, from: entry.data),
           geometry.hasValidReferenceGeometry {
            return geometry
        }
        let geometry = try HikingRouteGeoJSON.read(url).geometry
        try Task.checkCancellation()
        if let identity = HikingOfflineRouteKey(route: manifest.route), !denied(identity, namespace: scope),
           let bytes = try? JSONEncoder().encode(geometry) {
            await cache.store(bytes, for: key, generation: generation,
                              metadata: ["source": track.sha256, "digest": Self.hash(bytes)])
        }
        return geometry
    }

    private func index(at directory: URL, includeBlocked: Bool = false) throws -> HikingDownloadedRoute {
        guard HikingOfflinePolicy.owned(directory, by: workspace) else { throw HikingOfflineRouteError.incomplete }
        let marker = directory.appendingPathComponent("ready")
        let date = try marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let manifest = try readManifest(at: directory)
        guard let key = HikingOfflineRouteKey(route: manifest.route),
              directory.lastPathComponent == key.versionID.uuidString,
              directory.deletingLastPathComponent().lastPathComponent == key.routeID.uuidString,
              let date else { throw HikingOfflineRouteError.incomplete }
        let package = HikingDownloadedRoute(id: key, route: manifest.route, directory: directory, downloadedAt: date)
        if !includeBlocked { try checkOwnership(package) }
        return package
    }

    private func readManifest(at directory: URL) throws -> HikingOfflineManifest {
        let path = directory.appendingPathComponent("manifest.json")
        let marker = directory.appendingPathComponent("ready")
        guard try fileSize(marker) == 64, try fileSize(path) <= 24 * 1024 * 1024 else { throw HikingOfflineRouteError.incomplete }
        let bytes = try Data(contentsOf: path)
        guard try String(contentsOf: marker, encoding: .utf8) == Self.hash(bytes) else {
            throw HikingOfflineRouteError.incomplete
        }
        return try Self.decode(bytes, as: HikingOfflineManifest.self)
    }

    private static func decode<Value: Decodable>(_ bytes: Data, as type: Value.Type) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: bytes)
    }

    private func directory(_ key: HikingOfflineRouteKey, server: URL) -> URL {
        serverDirectory(server).appendingPathComponent(key.routeID.uuidString).appendingPathComponent(key.versionID.uuidString)
    }

    private func serverDirectory(_ server: URL) -> URL {
        workspace.appendingPathComponent(Self.hash(Data(server.absoluteString.utf8)))
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("files").appendingPathComponent(id.uuidString)
    }

    private func children(_ directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
    }

    private func makeDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var root = workspace
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try root.setResourceValues(options)
    }

    private func fileSize(_ url: URL) throws -> Int {
        // After an append, Foundation can still return the length read before the transfer.
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let properties = try fresh.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize else {
            throw HikingOfflineRouteError.incomplete
        }
        return size
    }

    private func verify(_ url: URL, size: Int, sha256: String) async throws {
        guard HikingOfflinePolicy.owned(url, by: workspace) else { throw HikingOfflineRouteError.incomplete }
        try await verifyTransfer(url, size: size, sha256: sha256)
    }

    // URLSession owns these transient file URLs until we verify and commit them.
    private func verifyTransfer(_ url: URL, size: Int, sha256: String) async throws {
        guard try fileSize(url) == size else { throw HikingOfflineRouteError.incomplete }
        try await Task.detached(priority: .utility) { try HikingOSSFiles.verify(url, size: size, sha256: sha256) }.value
        try Task.checkCancellation()
    }

    private func move(_ source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: source)
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }

    private func append(_ source: URL, to destination: URL, startingAt position: Int) throws {
        if position == 0 { try move(source, to: destination); return }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        do {
            try output.seek(toOffset: UInt64(position))
            while let bytes = try input.read(upToCount: 128 * 1024), !bytes.isEmpty { try output.write(contentsOf: bytes) }
            try output.synchronize()
        } catch {
            try? output.truncate(atOffset: UInt64(position))
            throw error
        }
    }
}
