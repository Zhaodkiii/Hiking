import Combine
import Foundation

/// Coordinates the app's consent, upload queue and account-scoped restore while the app can run.
final class HikingActivityCloudSync: ObservableObject {
    @Published private(set) var accountID: Int64?
    @Published private(set) var isEnabled = false
    @Published private(set) var isWorking = false
    @Published private(set) var message: String?

    @Published private(set) var uploading: Set<UUID> = []
    @Published private(set) var restoreFailures: [HikingRestoreFailure] = []
    private var selectedRetry: UUID?

    private let preferences: UserDefaults
    private var offlineSyncOwner: Int64?
    private weak var recording: HikingRecordingSession?
    private var uploader: HikingActivitySyncUploader?
    private var photoUploader: HikingPhotoUploader?
    @Published private(set) var wifiOnly = false

    func setWiFiOnly(_ value: Bool) {
        guard let accountID else { return }
        wifiOnly = value
        preferences.set(value, forKey: "hiking.photo.wifiOnly.\(accountID)")
        if value { photoUploader?.cancelTransfers() }
        photoUploader?.drain()
    }

    var resumePublication: (() async -> Void)?
    private var restorer: HikingCloudRestore?
    private var task: Task<Void, Never>?
    private var commitCheck: Task<Void, Never>?
    private var commitCheckAttempt = 0
    private var retryTimer: Task<Void, Never>?
    private var generation = UUID()
    private var needsAnotherPass = false
    private var ignoreBackoffOnNextPass = false

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
    }

    func bind(_ context: HikingOSSContext?, recording: HikingRecordingSession, offlineOwner: Int64? = nil) {
        message = nil
        if let offlineSyncOwner {
            try? self.recording?.store?.deactivateSyncOwner(offlineSyncOwner)
            self.offlineSyncOwner = nil
        }
        if let uploader {
            do { try uploader.clearActiveConsent() } catch { message = error.localizedDescription }
        }
        photoUploader?.stop()
        photoUploader = nil
        cancelWork()
        accountID = context?.accountID
        isEnabled = false
        uploader = nil
        restorer = nil
        self.recording = recording
        recording.activitySyncDidChange = { [weak self] in self?.wake() }
        // A shutter press only wakes the file queue. Do not poll remote history
        // or try to commit an unfinished activity on each photo.
        recording.livePhotoDidSave = { [weak self] in self?.photoUploader?.drain() }
        guard let store = recording.store else {
            if context != nil { message = "无法打开本机徒步记录。" }
            return
        }
        store.setCloudVisibility(owner: context?.accountID ?? offlineOwner)
        recording.reloadVisibleRecords()
        guard let context else {
            // Offline launch with a remembered owner may record now and transfer only
            // after authenticated rebinding. Never claim an unowned hike on login.
            if let offlineOwner, preferences.bool(forKey: consentKey(offlineOwner)) {
                try? store.activateSyncOwner(offlineOwner, includeExisting: false)
                offlineSyncOwner = offlineOwner
            }
            return
        }
        wifiOnly = preferences.bool(forKey: "hiking.photo.wifiOnly.\(context.accountID)")
        let accountID = context.accountID
        let uploader = HikingActivitySyncUploader(
            store: store, ownerID: accountID, api: context.api, files: context.files,
            sourceAccount: context.sourceAccount
        )
        self.uploader = uploader
        uploader.awaitingCommit = { [weak self] in self?.scheduleCommitCheck() }
        uploader.activityChanged = { [weak self, weak uploader] active in
            guard let self, self.uploader === uploader else { return }
            self.uploading = active
        }
        restoreFailures = (try? store.restoreFailures(owner: accountID)) ?? []
        restorer = HikingCloudRestore(store: store, owner: accountID, api: context.api, shouldContinue: { [weak self] in
            self?.isEnabled == true && (try? context.sourceAccount()) == accountID
        })
        if preferences.bool(forKey: consentKey(accountID)) { applyConsent() }
        photoUploader = HikingPhotoUploader(
            context: context, store: store, canSyncAll: { [weak self] in self?.isEnabled == true },
            wifiOnly: { [weak self] in self?.wifiOnly ?? true },
            changed: { [weak self] in self?.objectWillChange.send() },
            wake: { [weak self] in self?.wake() },
            completed: { [weak self] in
                guard let self else { return }
                self.wake()
                await self.task?.value
            }
        )
        retry()
    }

    func enable() {
        guard let accountID, applyConsent() else { return }
        preferences.set(true, forKey: consentKey(accountID))
        retry()
    }

    func disable() {
        guard let accountID, let uploader else { return }
        do {
            try uploader.clearActiveConsent()
            preferences.set(false, forKey: consentKey(accountID))
            isEnabled = false
            photoUploader?.cancelTransfers()
            cancelWork()
            wake()
            message = nil
        } catch { message = error.localizedDescription }
    }

    func enroll(_ record: HikingSavedRecord) {
        guard let accountID, let uploader, applyConsent() else { return }
        preferences.set(true, forKey: consentKey(accountID))
        do {
            try uploader.claim(recordID: record.id)
            retry()
        } catch { message = error.localizedDescription }
    }

    /// One immutable activity revision only. Never switches on future auto backup.
    func enrollForPublication(_ record: HikingSavedRecord) throws {
        guard let accountID, let store = recording?.store, let uploader else { throw HikingOSSFileError.accountChanged }
        _ = try uploader.status(recordID: record.id)
        try store.authorizePublicationSync(record.id, owner: accountID)
        retry()
    }

    var waitingForPhotoNetwork: Bool { photoUploader?.waitingForNetwork ?? true }

    func photoItems(for record: HikingSavedRecord) -> [HikingPhotoTransfer] {
        guard let accountID else { return [] }
        return (try? recording?.store?.photoTransfers(owner: accountID, activity: record.id)) ?? []
    }

    func restoreOriginal(_ item: HikingPhotoTransfer, data: Data) async throws {
        guard let accountID, let store = recording?.store else { throw HikingOSSFileError.accountChanged }
        let digest = await HikingReviewPhotos.digest(data)
        guard accountID == self.accountID, store === recording?.store else { throw HikingOSSFileError.accountChanged }
        try store.restoreOriginal(item, owner: accountID, verifiedData: data, digest: digest)
        wake()
    }

    func isUploadingPhoto(_ id: UUID) -> Bool { photoUploader?.uploading(id) == true }

    func hasPublicationConsent(_ record: HikingSavedRecord) -> Bool {
        guard let accountID else { return false }
        return (try? recording?.store?.publicationSyncIDs(owner: accountID).contains(record.id)) == true
    }

    func photoSummary(for record: HikingSavedRecord) -> String {
        let progress = photoProgress(for: record)
        if !isEnabled && !hasPublicationConsent(record) { return "照片同步已暂停" }
        if progress.failed > 0 { return "有 \(progress.failed) 张照片需要处理" }
        if progress.waitingForNetwork { return wifiOnly ? "等待 Wi-Fi" : "等待联网" }
        if photoItems(for: record).contains(where: { $0.remoteID == nil && $0.attempts > 0 }) { return "正在自动重试" }
        return "照片上传中"
    }

    func photoProgress(for record: HikingSavedRecord) -> HikingPhotoProgress {
        let items = photoItems(for: record)
        let local = items.isEmpty ? ((try? recording?.store?.unclaimedPhotoCount(record.id)) ?? 0) : 0
        return .init(total: items.count + local, uploaded: items.filter { $0.remoteID != nil }.count,
                     failed: items.filter(\.blocked).count, waitingForNetwork: waitingForPhotoNetwork)
    }

    func pendingSnapshot(for record: HikingSavedRecord) -> HikingPendingSnapshotInfo? {
        guard let state = activityState(for: record), !state.deleted, !state.hasConflict,
              let store = recording?.store else { return nil }
        return try? store.confirmedPublicationSnapshot(state: state)
    }

    func activityState(for record: HikingSavedRecord) -> HikingActivitySyncState? {
        try? uploader?.status(recordID: record.id)
    }

    func wake() {
        requestSync(ignoreBackoff: false)
    }

    func retry() {
        requestSync(ignoreBackoff: true)
    }

    func retryRestore(_ id: UUID) {
        guard isEnabled, !isWorking else { return }
        selectedRetry = id
        requestSync(ignoreBackoff: false)
    }

    /// A final PUT can race the server worker. Keep checking while the
    /// authorized snapshot is pending, even after a long worker outage.
    private func scheduleCommitCheck() {
        guard commitCheck == nil else { return }
        let seconds = [2, 5, 15, 30][commitCheckAttempt]
        commitCheckAttempt = min(commitCheckAttempt + 1, 3)
        let run = generation
        commitCheck = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.generation == run else { return }
            self.commitCheck = nil
            self.wake()
        }
    }

    /// Retry transient metadata and track failures independently of photo PUTs.
    /// Without this timer a failed final registration can wait until the next launch.
    private func scheduleActivityRetry(owner: Int64, store: HikingTrackStore) {
        retryTimer?.cancel()
        guard let rows = try? store.pendingActivitySync(ownerID: owner, dueOnly: false) else { return }
        let allowed: Set<String>? = isEnabled ? nil : ((try? store.publicationSyncIDs(owner: owner)) ?? [])
        let next = rows.filter {
            !$0.hasConflict && !$0.exceedsCapacity && (allowed?.contains($0.recordID) ?? true)
        }.compactMap(\.nextAttempt).min()
        guard let next else { return }
        let run = generation
        retryTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) } catch { return }
            guard let self, self.generation == run else { return }
            self.wake()
        }
    }

    private func requestSync(ignoreBackoff: Bool) {
        objectWillChange.send()
        guard let host = accountID, let uploader, let restorer, let store = recording?.store else { return }
        if ignoreBackoff { commitCheckAttempt = 0 }
        photoUploader?.drain(ignoreBackoff: ignoreBackoff)
        guard photoUploader?.offline == false,
              isEnabled || (try? store.publicationSyncIDs(owner: host).isEmpty) == false else { return }
        ignoreBackoffOnNextPass = ignoreBackoffOnNextPass || ignoreBackoff
        if task != nil {
            needsAnotherPass = true
            return
        }
        let run = generation
        isWorking = true
        task = Task { [weak self] in
            guard let self else { return }
            repeat {
                let shouldIgnoreBackoff = ignoreBackoffOnNextPass
                ignoreBackoffOnNextPass = false
                needsAnotherPass = false
                let retryID = selectedRetry
                selectedRetry = nil
                if retryID == nil {
                    let allowed: Set<String>? = isEnabled ? nil : ((try? store.publicationSyncIDs(owner: host)) ?? [])
                    await uploader.drain(ignoreBackoff: shouldIgnoreBackoff, allowed: allowed)
                }
                guard !Task.isCancelled, run == generation, accountID == host else { return }
                if retryID == nil {
                    await resumePublication?()
                    guard !Task.isCancelled, run == generation, accountID == host else { return }
                }
                // Once the upload and any authorized publication are committed,
                // remote restoration can wait for the next foreground pass.
                guard isEnabled, !HikingBackgroundPhotos.shared.hasBackgroundBudget else {
                    objectWillChange.send()
                    continue
                }
                do {
                    let restored = try await restorer.restore(retrying: retryID)
                    guard !Task.isCancelled, run == generation else { return }
                    recording?.reloadVisibleRecords()
                    if restored.pendingAcknowledgments > 0 { needsAnotherPass = true }
                    let conflicts = (try? recording?.store?.cloudRestoreConflicts(owner: host).count) ?? 0
                    message = conflicts > 0 ? "有 \(conflicts) 条活动需要核对。本机改动已保留。" : nil
                } catch {
                    guard !Task.isCancelled, run == generation else { return }
                    message = error.localizedDescription
                }
                restoreFailures = (try? recording?.store?.restoreFailures(owner: host)) ?? restoreFailures
                objectWillChange.send()
            } while needsAnotherPass
            task = nil
            isWorking = false
            scheduleActivityRetry(owner: host, store: store)
        }
    }

    @discardableResult
    private func applyConsent() -> Bool {
        guard let uploader else { return false }
        do {
            try uploader.setActiveConsent(includeExisting: false)
            isEnabled = true
            message = nil
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    private func cancelWork() {
        restoreFailures = []
        selectedRetry = nil
        uploading = []
        generation = UUID()
        retryTimer?.cancel()
        retryTimer = nil
        commitCheck?.cancel()
        commitCheck = nil
        commitCheckAttempt = 0
        task?.cancel()
        task = nil
        isWorking = false
        needsAnotherPass = false
        ignoreBackoffOnNextPass = false
    }

    private func consentKey(_ accountID: Int64) -> String {
        "hiking.activityCloudSync.enabled.\(accountID)"
    }
}
