import Foundation

/// The first page is a read-only placeholder. Never replay server cursors, call
/// mutations or authorize a recording from cached membership information.
struct HikingPlanSnapshot {
    struct Entry: Codable {
        let items: [HikingPlan]
        let savedAt: Date
    }

    let folder: URL
    let identity: URL

    init(server: URL, accountID: Int64?, key: [String], workspace: URL = HikingFiles.root) {
        let owner = accountID.map { "account-\($0)" } ?? "guest"
        let host = HikingCacheKey.digest([server.absoluteString])
        folder = workspace.appending(path: "\(owner)/PlanSnapshots/\(host)", directoryHint: .isDirectory)
        identity = folder.appending(path: HikingCacheKey.digest(key) + ".json")
    }

    func refresh<Value>(preview: (Entry) -> Void, request: () async throws -> Value,
                        items: (Value) -> [HikingPlan]) async throws -> Value {
        let store = PlanSnapshotFiles.shared
        let (generation, bytes) = await store.begin(identity)
        do {
            try Task.checkCancellation()
            if let bytes, let entry = try? JSONDecoder().decode(Entry.self, from: bytes),
               (0...43_200).contains(Date().timeIntervalSince(entry.savedAt)) {
                preview(entry)
            }
            let value = try await request()
            try Task.checkCancellation()
            let entry = Entry(items: items(value), savedAt: Date())
            let data = try? JSONEncoder().encode(entry)
            try await store.commit(data, file: identity, generation: generation)
            try Task.checkCancellation()
            return value
        } catch {
            await store.finish(identity, generation: generation)
            if case let DestinationAPIError.http(code, _) = error, [401, 403, 404, 410].contains(code) {
                await store.clear(folder)
            }
            throw error
        }
    }

    func clear() async {
        await PlanSnapshotFiles.shared.clear(folder)
    }
}

extension DestinationAPI {
    func planSnapshot(_ key: [String]) -> HikingPlanSnapshot {
        HikingPlanSnapshot(server: baseURL, accountID: accountID, key: key)
    }
}

/// Keep account-specific responses out of the public discovery cache.
private actor PlanSnapshotFiles {
    static let shared = PlanSnapshotFiles()
    private var pending: [URL: UUID] = [:]
    private let memory = NSCache<NSURL, NSData>()

    init() {
        memory.totalCostLimit = 4_000_000
        memory.countLimit = 16
    }

    func begin(_ file: URL) -> (UUID, Data?) {
        let token = UUID()
        pending[file] = token
        if let hit = memory.object(forKey: file as NSURL) { return (token, hit as Data) }
        return (token, try? HikingFiles.read(file))
    }

    func finish(_ file: URL, generation: UUID) {
        if pending[file] == generation { pending[file] = nil }
    }

    func commit(_ data: Data?, file: URL, generation: UUID) throws {
        guard pending[file] == generation else { throw CancellationError() }
        pending[file] = nil
        guard let data, !Task.isCancelled else { return }
        let directory = file.deletingLastPathComponent()
        do {
            try HikingFiles.prepare(directory)
            try HikingFiles.write(data, to: file)
            memory.setObject(data as NSData, forKey: file as NSURL, cost: data.count)
            let files = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey])
            guard files.count > 32 else { return }
            let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            for (old, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(32) {
                try? FileManager.default.removeItem(at: old)
                memory.removeObject(forKey: old as NSURL)
            }
        } catch { /* A full disk must not prevent displaying the response. */ }
    }

    func clear(_ directory: URL) {
        pending = pending.filter { $0.key.deletingLastPathComponent() != directory }
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
    }
}
