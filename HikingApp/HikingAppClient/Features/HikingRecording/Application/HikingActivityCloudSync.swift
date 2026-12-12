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
    private weak var recording: HikingRecordingSession?
    private var uploader: HikingActivitySyncUploader?
    private var restorer: HikingCloudRestore?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var needsAnotherPass = false
    private var ignoreBackoffOnNextPass = false

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
    }

    func bind(_ context: HikingOSSContext?, recording: HikingRecordingSession, offlineOwner: Int64? = nil) {
        message = nil
        if let uploader {
            do { try uploader.clearActiveConsent() } catch { message = error.localizedDescription }
        }
        cancelWork()
        accountID = context?.accountID
        isEnabled = false
        uploader = nil
        restorer = nil
        self.recording = recording
        recording.activitySyncDidChange = { [weak self] in self?.wake() }
        guard let store = recording.store else {
            if context != nil { message = "无法打开本机徒步记录。" }
            return
        }
        store.setCloudVisibility(owner: context?.accountID ?? offlineOwner)
        recording.reloadVisibleRecords()
        guard let context else { return }
        let accountID = context.accountID
        let uploader = HikingActivitySyncUploader(
            store: store, ownerID: accountID, api: context.api, files: context.files,
            sourceAccount: context.sourceAccount
        )
        self.uploader = uploader
        uploader.activityChanged = { [weak self, weak uploader] active in
            guard let self, self.uploader === uploader else { return }
            self.uploading = active
        }
        restoreFailures = (try? store.restoreFailures(owner: accountID)) ?? []
        restorer = HikingCloudRestore(store: store, owner: accountID, api: context.api, shouldContinue: { [weak self] in
            self?.isEnabled == true && (try? context.sourceAccount()) == accountID
        })
        if preferences.bool(forKey: consentKey(accountID)) {
            applyConsent()
            retry()
        }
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
            cancelWork()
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

    private func requestSync(ignoreBackoff: Bool) {
        objectWillChange.send()
        guard isEnabled, let host = accountID, let uploader, let restorer else { return }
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
                if retryID == nil { await uploader.drain(ignoreBackoff: shouldIgnoreBackoff) }
                guard !Task.isCancelled, run == generation, accountID == host else { return }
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
