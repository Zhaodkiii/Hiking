import Foundation
import Network

/// A single producer consumes a durable queue. Running transfers are bounded and
/// independent, so a slow or damaged photo never makes us re-send another one.
@MainActor
final class HikingPhotoUploader {
    private let context: HikingOSSContext
    private let store: HikingTrackStore
    private let monitor = NWPathMonitor()
    private var connected = false
    private var usesWiFi = false
    private var scheduled: Task<Void, Never>?
    private var transfers: [UUID: Task<Void, Never>] = [:]
    private var running: [UUID: HikingPhotoTransfer] = [:]
    private var reconciling: Task<Void, Never>?
    private var stopped = false
    private let canSyncAll: () -> Bool
    private let wifiOnly: () -> Bool
    private let changed: () -> Void
    private let wake: () -> Void
    private let completed: () async -> Void
    var offline: Bool { !connected }
    var waitingForNetwork: Bool { !connected || (wifiOnly() && !usesWiFi) }

    init(context: HikingOSSContext, store: HikingTrackStore, canSyncAll: @escaping () -> Bool,
         wifiOnly: @escaping () -> Bool, changed: @escaping () -> Void, wake: @escaping () -> Void,
         completed: @escaping () async -> Void) {
        self.context = context
        self.store = store
        self.canSyncAll = canSyncAll
        self.wifiOnly = wifiOnly
        self.changed = changed
        self.wake = wake
        self.completed = completed
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                let wasOffline = self.offline
                let wasWaiting = self.waitingForNetwork
                self.connected = satisfied
                self.usesWiFi = wifi
                self.changed()
                if wasWaiting && !self.waitingForNetwork { self.drain(ignoreBackoff: true) }
                if wasOffline && satisfied { self.wake() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "hiking.photo.path"))
        HikingBackgroundPhotos.shared.needsReconciliation = { [weak self] in self?.drain(ignoreBackoff: true) }
        reconciling = Task { [weak self] in
            guard let self else { return }
            let valid = (try? pending()) ?? []
            await HikingBackgroundPhotos.shared.cancelOrphans(owner: context.accountID, validIDs: Set(valid.map(\.id)))
            drain()
        }
    }

    func uploading(_ id: UUID) -> Bool { transfers[id] != nil }

    func stop() {
        stopped = true
        monitor.cancel()
        HikingBackgroundPhotos.shared.endBackgroundBudget()
        reconciling?.cancel()
        cancelTransfers()
    }

    func cancelTransfers() {
        scheduled?.cancel()
        for transfer in transfers.values { transfer.cancel() }
    }

    private func pending(runnable: Bool = false) throws -> [HikingPhotoTransfer] {
        guard try context.sourceAccount() == context.accountID else { throw HikingOSSFileError.accountChanged }
        return try store.photoTransfers(owner: context.accountID, pendingOnly: true, runnable: runnable, consentOnly: !canSyncAll())
    }

    func drain(ignoreBackoff: Bool = false) {
        guard !stopped, let work = try? pending(runnable: true) else { return }
        scheduled?.cancel()
        for (id, item) in running {
            if (try? store.isPending(item, owner: context.accountID)) == false ||
                (!canSyncAll() && (try? store.publicationSyncIDs(owner: context.accountID).contains(item.activity)) != true) {
                transfers[id]?.cancel()
            }
        }
        guard !waitingForNetwork else { return }
        var next: Date?
        for item in work where !item.blocked && transfers[item.id] == nil {
            if !ignoreBackoff, let due = item.retryAt, due > .now {
                next = min(next ?? due, due)
                continue
            }
            guard transfers.count < 2 else { break }
            running[item.id] = item
            transfers[item.id] = Task { [weak self] in
                guard let self else { return }
                await send(item)
                transfers[item.id] = nil
                running[item.id] = nil
                if !stopped {
                    changed()
                    drain()
                    if (try? store.hasPendingPhotos(owner: context.accountID, activity: item.activity)) == false,
                       (try? store.syncActivityState(recordID: item.activity)?.isPending) == true {
                        await completed()
                    }
                    if transfers.isEmpty { HikingBackgroundPhotos.shared.endBackgroundBudget() }
                }
            }
        }
        if let next {
            scheduled = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 0.05))) } catch { return }
                self?.drain()
            }
        }
    }

    private func send(_ transfer: HikingPhotoTransfer) async {
        let owner = context.accountID
        func validate() throws {
            try Task.checkCancellation()
            guard !stopped, try context.sourceAccount() == owner,
                  try store.isPending(transfer, owner: owner) else { throw CancellationError() }
            if !canSyncAll(), try !store.publicationSyncIDs(owner: owner).contains(transfer.activity) {
                throw CancellationError()
            }
        }
        do {
            let fileID = try await context.files.uploadPhoto(transfer, owner: owner, wifiOnly: wifiOnly(), prepared: {
                try self.store.rememberDigest($0, for: transfer, owner: owner)
            }, validate: validate)
            try validate()
            try store.acknowledgePhoto(transfer, owner: owner, fileID: fileID)
        } catch {
            guard (try? validate()) != nil, !waitingForNetwork else { return }
            let blocked: Bool
            switch error {
            case HikingOSSFileError.invalidStagingObject:
                // A damaged staging copy is replaceable. Re-probe the same
                // upload before the next PUT, keeping confirmed photos intact.
                blocked = transfer.attempts >= 2
            case HikingOSSFileError.corruptFile, HikingOSSFileError.unsupportedPhoto,
                 HikingOSSFileError.apiStatus(422),
                 HikingOSSFileError.apiStatus(409), HikingOSSFileError.anotherAccount:
                blocked = true
            default:
                blocked = !FileManager.default.fileExists(atPath: transfer.file.path)
            }
            try? store.failPhoto(transfer, owner: owner, blocked: blocked,
                                 retryAfter: (error as? HikingOSSFileError)?.retryDelay)
        }
    }
}
