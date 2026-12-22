import Foundation
import Combine

/// One file per activity. Drafts and admitted jobs have independent lifetimes:
/// editing a text field cannot overwrite an outstanding cancellation or receipt.
struct HikingPublicationOutbox {
    let account: Int64
    var root: URL = URL.applicationSupportDirectory.appending(path: "HikingPublicationOutbox", directoryHint: .isDirectory)
    private var folder: URL { root.appending(path: String(account), directoryHint: .isDirectory) }
    private func url(_ activity: UUID) -> URL { folder.appending(path: activity.uuidString + ".json") }

    func all() throws -> [UUID: HikingPublicationIntent] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        var values: [UUID: HikingPublicationIntent] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "json" {
            let intent = try JSONDecoder().decode(HikingPublicationIntent.self, from: Data(contentsOf: file))
            guard intent.account == account, file.lastPathComponent == url(intent.activityID).lastPathComponent
            else { throw DestinationAPIError.response }
            values[intent.activityID] = intent
        }
        return values
    }

    func save(_ value: HikingPublicationIntent) throws {
        guard value.account == account else { throw DestinationAPIError.signIn }
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
        try JSONEncoder().encode(value).write(to: url(value.activityID),
                                              options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ activity: UUID) throws {
        if FileManager.default.fileExists(atPath: url(activity).path) {
            try FileManager.default.removeItem(at: url(activity))
        }
    }
}

@MainActor
final class HikingPublicationCoordinator: ObservableObject {
    static let shared = HikingPublicationCoordinator()
    @Published private(set) var intents: [UUID: HikingPublicationIntent] = [:]
    @Published private(set) var completion = 0
    @Published private(set) var storageError: String?
    private var owner: Int64?
    private var outbox: HikingPublicationOutbox?
    private var worker: Task<Void, Never>?
    private var generation = UUID()
    private var processing: Set<UUID> = []
    private var observed: Set<UUID> = []
    private var polls: [UUID: Int] = [:]
    private var attempts: [UUID: Int] = [:]
    private var due: [UUID: Date] = [:]

    func intent(owner account: Int64?, activity: String) -> HikingPublicationIntent? {
        guard let account, account == owner, let id = UUID(uuidString: activity) else { return nil }
        return intents[id]
    }

    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        processing.removeAll()
        polls.removeAll()
        attempts.removeAll()
        due.removeAll()
    }

    private func bind(_ account: Int64) throws {
        guard owner != account || outbox == nil else { return }
        stop()
        observed.removeAll()
        owner = account
        intents = [:]
        outbox = nil
        let box = HikingPublicationOutbox(account: account)
        intents = try box.all()
        outbox = box
        storageError = nil
    }

    private func persist(_ value: HikingPublicationIntent) throws {
        guard let outbox, owner == value.account else { throw DestinationAPIError.signIn }
        try outbox.save(value)
        intents[value.activityID] = value
    }

    private func remove(_ activity: UUID) throws {
        guard let outbox else { throw DestinationAPIError.signIn }
        try outbox.remove(activity)
        intents.removeValue(forKey: activity)
        due.removeValue(forKey: activity)
        polls.removeValue(forKey: activity)
        attempts.removeValue(forKey: activity)
        completion += 1
    }

    func enqueue(_ value: HikingPublicationIntent, api: DestinationAPI,
                 cloud: HikingActivityCloudSync, session: HikingRecordingSession) throws {
        guard api.accountID == value.account, cloud.accountID == value.account else { throw DestinationAPIError.signIn }
        try bind(value.account)
        guard intents[value.activityID] == nil else { throw DestinationAPIError.http(409, "ACTIVE_PUBLICATION") }
        try persist(value)
        wake(api: api, cloud: cloud, session: session)
    }

    func selectDestination(_ destination: HikingActivityDestination, for intent: HikingPublicationIntent,
                           api: DestinationAPI, cloud: HikingActivityCloudSync, session: HikingRecordingSession) throws {
        guard let account = api.accountID, account == owner, cloud.accountID == account,
              var current = intents[intent.activityID], current.key == intent.key,
              current.needsDestination == true, current.phase == .review, current.canDiscardLocally,
              var fields = current.input, fields.destinationId == nil, var scope = current.scope,
              scope.destination == nil, let raw = destination.id, let id = UUID(uuidString: raw) else {
            throw HikingQuickPublication.Failure.sourceChanged
        }
        fields.destinationId = raw
        fields.destinationName = destination.name
        fields.destinationRevision = nil
        scope.destination = id
        current.input = fields
        current.scope = scope
        current.needsDestination = nil
        current.issue = nil
        current.phase = .waitingSync
        try persist(current)
        due[current.activityID] = nil
        wake(api: api, cloud: cloud, session: session)
    }

    func acknowledgePublication(_ value: HikingPublicationIntent, account: Int64?) throws {
        guard let account, account == value.account, owner == account,
              let current = intents[value.activityID], current.key == value.key,
              current.phase == .publishedBeforeCancel else { return }
        try remove(value.activityID)
    }

    func cancel(_ value: HikingPublicationIntent, api: DestinationAPI, cloud: HikingActivityCloudSync,
                session: HikingRecordingSession) throws {
        guard let account = api.accountID, account == value.account, owner == account,
              let current = intents[value.activityID], current.key == value.key, current.phase != .publishedBeforeCancel else { return }
        try recordCancellation(current)
        wake(api: api, cloud: cloud, session: session)
    }

    func cancelForActivityDeletion(account: Int64, activityID: UUID) throws {
        try bind(account)
        guard let current = intents[activityID], current.phase != .publishedBeforeCancel else { return }
        try recordCancellation(current)
    }

    private func recordCancellation(_ intent: HikingPublicationIntent) throws {
        var current = intent
        // After any POST, even a subsequent GET 404 cannot exclude a late
        // arrival. Persist cancel-by-key instead of dropping the intent.
        if current.canDiscardLocally {
            try remove(current.activityID)
        } else {
            current.phase = .cancelling
            current.issue = nil
            try persist(current)
            due.removeValue(forKey: current.activityID)
        }
    }

    func restore(api: DestinationAPI, cloud: HikingActivityCloudSync,
                 session: HikingRecordingSession, activity: UUID? = nil) async {
        guard let account = api.accountID, cloud.accountID == account else { return }
        wake(api: api, cloud: cloud, session: session)
        let run = generation
        var cursor: String?
        do {
            repeat {
                let page = try await api.activePublications(activity: activity, cursor: cursor)
                guard generation == run, owner == account, cloud.accountID == account, !Task.isCancelled else { return }
                for job in page.items where !job.finished && intents[job.activityId] == nil {
                    try persist(.init(account: account, activityID: job.activityId, key: UUID(), title: job.title,
                                      phase: .accepted, previewID: job.previewId, job: job))
                }
                cursor = page.nextCursor
            } while cursor != nil
            wake(api: api, cloud: cloud, session: session)
        } catch {
            // Offline restoration always starts with the on-device queue.
        }
    }

    func showProgress(_ id: UUID, visible: Bool) {
        polls[id] = nil
        if visible {
            observed.insert(id)
            due[id] = nil
        } else {
            observed.remove(id)
            if intents[id]?.phase == .accepted { due[id] = Date().addingTimeInterval(30) }
        }
    }

    static func pollDelay(job: HikingPublicationJob, visible: Bool, count: Int) -> TimeInterval {
        if job.state == "blocked" || job.state == "needs_review" { return 60 }
        let fallback = [2, 5, 15][min(max(0, count), 2)]
        let delay = job.retryAfterS.flatMap { $0 > 0 ? $0 : nil } ?? fallback
        return TimeInterval(max(visible ? 2 : 30, delay))
    }

    private func schedulePoll(_ job: HikingPublicationJob) {
        let id = job.activityId
        let count = polls[id, default: 0]
        due[id] = Date().addingTimeInterval(Self.pollDelay(job: job, visible: observed.contains(id), count: count))
        polls[id] = min(2, count + 1)
    }

    func wake(api: DestinationAPI, cloud: HikingActivityCloudSync, session: HikingRecordingSession) {
        guard let account = api.accountID, cloud.accountID == account else { return }
        do { try bind(account) }
        catch { storageError = "无法读取本机发布队列，请检查存储空间。"; return }
        guard worker == nil, hasWork else { return }
        let run = generation
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if generation == run { worker = nil } }
            while !Task.isCancelled, generation == run, cloud.accountID == account, hasWork {
                await process(api: api, cloud: cloud, session: session, run: run)
                if !hasWork { break }
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
    }

    func resumeAfterTransfer(api: DestinationAPI, cloud: HikingActivityCloudSync, session: HikingRecordingSession) async {
        guard let account = api.accountID, cloud.accountID == account else { return }
        do { try bind(account) }
        catch { storageError = "无法读取本机发布队列。"; return }
        for value in intents.values where value.phase == .waitingSync { due.removeValue(forKey: value.activityID) }
        await process(api: api, cloud: cloud, session: session, run: generation)
    }

    private var hasWork: Bool { intents.values.contains { $0.needsPolling } }

    private func process(api: DestinationAPI, cloud: HikingActivityCloudSync,
                         session: HikingRecordingSession, run: UUID) async {
        for value in Array(intents.values) {
            guard !Task.isCancelled, generation == run, cloud.accountID == owner else { return }
            let id = value.activityID
            guard value.needsPolling, due[id, default: .distantPast] <= Date(),
                  intents[id]?.key == value.key, intents[id]?.phase == value.phase,
                  processing.insert(id).inserted else { continue }
            defer { if generation == run { processing.remove(id) } }
            do {
                try await advance(value, api: api, cloud: cloud, session: session, run: run)
                if generation == run { attempts[id] = nil }
            } catch {
                guard !Task.isCancelled, generation == run, owner == cloud.accountID,
                      var current = intents[id], current.key == value.key else { continue }
                if current.phase == .cancelling, value.phase != .cancelling { continue }
                let index = min(attempts[id, default: 0], 4)
                attempts[id] = index + 1
                due[id] = Date().addingTimeInterval([5, 15, 60, 120, 300][index])
                if case DestinationAPIError.http(let status, let code) = error,
                   [400, 403, 404, 409, 410, 422].contains(status), current.job == nil, current.phase != .cancelling {
                    if status == 410, code == "ROUTE_PREVIEW_EXPIRED", current.approvedPreviewHash != nil,
                       current.input != nil, current.localRevision != nil, current.pendingRequest == nil {
                        // Rebuild only from the approved revision. A replaced preview cannot broaden consent.
                        current.phase = .waitingSync
                        current.issue = "正在重新核对公开范围。"
                        do { try persist(current) } catch { storageError = "无法保存发布进度。" }
                        continue
                    }
                    if code == "SNAPSHOT_NOT_FOUND", current.pendingRequest != nil {
                        // Preserve the exact request across registration/commit races.
                        current.phase = .prepared
                        current.issue = "正在确认活动同步进度，稍后自动继续。"
                        do { try persist(current) } catch { storageError = "无法保存发布进度。" }
                        continue
                    }
                    if code == "PUBLICATION_CANCELLED" {
                        do { try remove(id) } catch { storageError = "无法更新发布状态。" }
                        continue
                    }
                    current.phase = .review
                    current.issue = code == "ROUTE_PHOTO_POSITION_REQUIRED" || code == "ROUTE_PHOTO_CONFIRMATION_MISMATCH"
                        ? "照片没有位置信息，请核对起终点隐藏范围。"
                        : "记录、地点或公开权限已变化，请重新预览。"
                } else if current.phase == .cancelling {
                    current.issue = "取消待确认，线路可能已发布。"
                } else if case DestinationAPIError.signIn = error {
                    current.issue = "请登录原账号继续。"
                } else {
                    current.issue = "暂时无法连接，已保存进度，将自动重试。"
                }
                do { try persist(current) } catch { storageError = "无法保存发布进度。" }
            }
        }
    }

    private func advance(_ original: HikingPublicationIntent, api: DestinationAPI,
                         cloud: HikingActivityCloudSync, session: HikingRecordingSession, run: UUID) async throws {
        var value = original
        let id = value.activityID
        func active() -> Bool {
            !Task.isCancelled && generation == run && cloud.accountID == value.account &&
                intents[id]?.key == value.key && intents[id]?.phase == value.phase
        }
        func review(_ message: String) throws {
            value.phase = .review
            value.issue = message
            try persist(value)
        }
        if value.phase == .waitingSync || value.phase == .prepared, let revision = value.localRevision {
            guard let record = session.records.first(where: { UUID(uuidString: $0.id) == id }),
                  let state = cloud.activityState(for: record), !state.deleted else {
                try review("找不到原始记录，请确认活动是否仍在本机。")
                return
            }
            guard !state.hasConflict, state.localRevision == revision else {
                try review("记录已更新，请重新核对标记和照片。")
                return
            }
            let registered = value.phase == .waitingSync && value.approvedPreviewHash == nil ? cloud.pendingSnapshot(for: record) : nil
            if state.isPending, registered == nil, value.pendingRequest == nil {
                if state.exceedsCapacity {
                    try review("轨迹超过可同步容量，请检查徒步记录。")
                } else if (value.issue == nil) != (state.failureDescription == nil) {
                    value.issue = state.failureDescription == nil ? nil : "活动同步未完成，请检查照片与网络。"
                    try persist(value)
                }
                return
            }
            let target = state.serverRevision + (state.isPending ? 1 : 0)
            guard state.ownerID == value.account, value.sourceRevision == target,
                  let store = session.store else {
                try review("轨迹或活动版本已变化，请重新预览。")
                return
            }
            let lines = try store.segments(for: record.id)
            guard value.trackHash == HikingLocalPublication.digest(lines) else {
                try review("轨迹或活动版本已变化，请重新预览。")
                return
            }
            if value.phase == .waitingSync, let input = value.input, input.destinationId == nil {
                // Match only the visible track. A transport failure leaves the intent queued.
                let match = try await HikingQuickPublication.candidate(api: api, path: PublicationPath(lines), input: input)
                guard active() else { return }
                guard let match, value.bindDestination(match) else {
                    value.needsDestination = true
                    try review("未找到明确匹配的地点，请选择所属地点后发布。")
                    return
                }
                let files = HikingRoutePublicationFiles(accountID: value.account, activityID: id)
                if var draft = try files.read(), draft.input == input, let resolved = value.input {
                    draft.input = resolved
                    try files.write(draft)
                }
                try persist(value)
                // Re-read the activity after the network hop before signing anything.
                // A bound destination skips this branch on the second pass.
                guard active() else { return }
                try await advance(value, api: api, cloud: cloud, session: session, run: run)
                return
            }
            if let registered {
                guard registered.localRevision == revision, let input = value.input, let scope = value.scope,
                      (value.approvedPhotoHashes ?? [:]).allSatisfy({ registered.photoSHA256[$0.key] == $0.value }) else {
                    try review("照片或活动版本已变化，请重新预览。")
                    return
                }
                value.pendingRequest = try HikingPendingPublicationRequest(
                    activityID: id, snapshotID: registered.snapshotID, trackSHA256: registered.trackSHA256,
                    photoSHA256: registered.photoSHA256, input: input, previous: value.previous, scope: scope)
                value.previewID = registered.snapshotID
                value.phase = .prepared
                value.issue = nil
                try persist(value)
            }
            if value.phase == .waitingSync {
                guard let input = value.input, let destination = input.destinationId else { throw DestinationAPIError.response }
                let activity = try await api.publicationActivity(id, revision: Int64(state.serverRevision))
                guard active() else { return }
                guard activity.trackFileID == state.trackFileID else {
                    try review("轨迹版本已变化，请重新预览。")
                    return
                }
                let preview = try await api.publicationPreview(input: input, destinationID: destination,
                                                              activity: activity, published: value.previous)
                guard active() else { return }
                guard value.matchesApproval(preview),
                      let latest = cloud.activityState(for: record), !latest.deleted, !latest.hasConflict,
                      latest.localRevision == revision, latest.serverRevision == state.serverRevision,
                      latest.trackFileID == state.trackFileID else {
                    try review("云端公开范围与本机预览不一致，请核对后重新发布。")
                    return
                }
                value.previewID = preview.id
                value.approvedPreviewHash = preview.scopeHash
                value.phase = .prepared
                try persist(value)
            }
        }
        guard active(), let preview = value.previewID else { return }
        let response: HikingPublicationJob
        switch value.phase {
        case .cancelling:
            do {
                try await api.cancelPublication(id: value.job?.jobId, key: value.key)
                if active() { try remove(id) }
                return
            } catch DestinationAPIError.http(409, _) {
                response = try await api.publicationJob(id: value.job?.jobId, key: value.key)
            }
        case .accepted, .uncertain:
            do {
                response = try await api.publicationJob(id: value.job?.jobId, key: value.key)
            } catch DestinationAPIError.http(404, _) where value.phase == .uncertain {
                guard active() else { return }
                value.phase = .prepared
                try persist(value)
                return
            }
        case .prepared:
            value.phase = .uncertain
            value.hasAttemptedSubmission = true
            try persist(value)
            if let request = value.pendingRequest {
                response = try await api.createPublication(snapshot: request, key: value.key)
            } else {
                response = try await api.createPublication(previewID: preview, key: value.key)
            }
        case .review, .waitingSync, .publishedBeforeCancel: return
        }
        guard active() else { return }
        guard value.merge(response) else {
            if let job = value.job { schedulePoll(job) }
            else { due[id] = Date().addingTimeInterval(5) }
            return
        }
        if response.state == "cancelled" {
            try remove(id)
        } else if response.state == "published", let route = response.result {
            let files = HikingRoutePublicationFiles(accountID: value.account, activityID: id)
            var draft = (try files.read()) ?? HikingRoutePublicationDraft()
            draft.lastPreviewID = nil
            draft.submission = nil
            draft.published = .init(routeID: route.id, versionID: route.versionId, versionNo: route.versionNo)
            try files.write(draft)
            if value.phase == .publishedBeforeCancel {
                try persist(value)
                completion += 1
            } else {
                try remove(id)
            }
            await HikingCatalogSync.shared.published()
        } else {
            try persist(value)
            schedulePoll(response)
        }
    }
}
