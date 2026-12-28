import CoreLocation
import Foundation
import Combine

/// One file per activity. Drafts and admitted jobs have independent lifetimes:
/// editing a text field cannot overwrite an outstanding cancellation or receipt.
struct HikingPublicationOutbox {
    let account: Int64
    var root: URL = HikingFiles.root
    private var folder: URL { root.appending(path: "account-\(account)/PublicationOutbox", directoryHint: .isDirectory) }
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
        attempts.removeAll()
        due.removeAll()
    }

    private func bind(_ account: Int64) throws {
        guard owner != account || outbox == nil else { return }
        stop()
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
        attempts.removeValue(forKey: activity)
        completion += 1
    }

    func enqueue(_ value: HikingPublicationIntent, api: DestinationAPI,
                 cloud: HikingActivityCloudSync, session: HikingRecordingSession) throws {
        guard api.accountID == value.account, cloud.publicationOwner == value.account else { throw DestinationAPIError.signIn }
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

    // Persist the privacy request before any network hop. If publication won
    // the race, the server resolves its receipt under the same owner lock.
    func makePrivate(activity: UUID, published: HikingOwnedRoute?, api: DestinationAPI,
                     cloud: HikingActivityCloudSync, session: HikingRecordingSession) throws {
        guard let account = api.accountID, cloud.publicationOwner == account else { throw DestinationAPIError.signIn }
        try bind(account)
        if var current = intents[activity] {
            current.makePrivate = true
            if current.phase == .publishedBeforeCancel { current.phase = .cancelling }
            try recordCancellation(current)
        } else if let published, published.sourceActivityId == activity {
            let intent = HikingPublicationIntent(account: account, activityID: activity, key: UUID(),
                title: published.route.title, phase: .cancelling, makePrivate: true, result: published.published)
            try persist(intent)
        } else { throw DestinationAPIError.response }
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
        guard let account = api.accountID, cloud.publicationOwner == account else { return }
        do { try bind(account) }
        catch { storageError = L10n.ui("无法读取本机发布队列。"); return }
        wake(api: api, cloud: cloud, session: session)
    }

    func wake(api: DestinationAPI, cloud: HikingActivityCloudSync, session: HikingRecordingSession) {
        guard let account = api.accountID, cloud.accountID == account else { return }
        do { try bind(account) }
        catch { storageError = L10n.ui("无法读取本机发布队列，请检查存储空间。"); return }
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
        catch { storageError = L10n.ui("无法读取本机发布队列。"); return }
        for value in intents.values where value.phase == .waitingSync { due.removeValue(forKey: value.activityID) }
        await process(api: api, cloud: cloud, session: session, run: generation)
    }

    private var hasWork: Bool { intents.values.contains { $0.needsWork } }

    private func process(api: DestinationAPI, cloud: HikingActivityCloudSync,
                         session: HikingRecordingSession, run: UUID) async {
        for value in Array(intents.values) {
            guard !Task.isCancelled, generation == run, cloud.accountID == owner else { return }
            let id = value.activityID
            guard value.needsWork, due[id, default: .distantPast] <= Date(),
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
                   [400, 403, 404, 409, 410, 422].contains(status), current.phase != .cancelling {
                    if code == "PUBLICATION_CANCELLED" {
                        do { try remove(id) } catch { storageError = L10n.ui("无法更新发布状态。") }
                        continue
                    }
                    current.phase = .review
                    current.issue = code == "ROUTE_PHOTO_POSITION_REQUIRED" || code == "ROUTE_PHOTO_CONFIRMATION_MISMATCH"
                        ? L10n.ui("照片没有位置信息，请核对起终点隐藏范围。")
                        : L10n.ui("记录、地点或公开权限已变化，请重新预览。")
                } else if Self.requiresLocalRepair(error) {
                    current.phase = .review
                    current.issue = L10n.ui("原始照片或轨迹不可用，请在本机恢复后重新预览。")
                } else if current.phase == .cancelling {
                    current.issue = L10n.ui("取消待确认，线路可能已发布。")
                } else if case DestinationAPIError.signIn = error {
                    current.issue = L10n.ui("请登录原账号继续。")
                } else {
                    current.issue = L10n.ui("暂时无法连接，已保存进度，将自动重试。")
                }
                do { try persist(current) } catch { storageError = L10n.ui("无法保存发布进度。") }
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
        if value.phase != .cancelling, let revision = value.localRevision {
            let folder = try api.packageFolder(value.key)
            var saved = try await RouteClientPackage.read(folder, key: value.key)
            guard active() else { return }
            if saved?.submitted == true {
                // A crash after POST must not lose the receipt, even if the
                // original activity was edited while we were offline.
                do {
                    let receipt = try await api.publicationReceipt(value.key)
                    guard active() else { return }
                    try await complete(receipt, for: value, api: api)
                    return
                } catch DestinationAPIError.http(404, _) {
                    guard active() else { return }
                    saved?.submitted = false
                }
            }
            guard let record = session.records.first(where: { UUID(uuidString: $0.id) == id }),
                  let state = cloud.activityState(for: record), !state.deleted else {
                try review(L10n.ui("找不到原始记录，请确认活动是否仍在本机。"))
                return
            }
            guard !state.hasConflict, state.localRevision == revision else {
                try review(L10n.ui("记录已更新，请重新核对标记和照片。"))
                return
            }
            if state.isPending {
                if state.exceedsCapacity {
                    try review(L10n.ui("轨迹超过可同步容量，请检查徒步记录。"))
                } else if (value.issue == nil) != (state.failureDescription == nil) {
                    value.issue = state.failureDescription == nil ? nil : L10n.ui("活动同步未完成，请检查照片与网络。")
                    try persist(value)
                }
                return
            }
            guard state.ownerID == value.account, value.sourceRevision == state.serverRevision,
                  let store = session.store else {
                try review(L10n.ui("轨迹或活动版本已变化，请重新预览。"))
                return
            }
            var samples: [[HikingGPXPoint]] = []
            let lines: [[CLLocationCoordinate2D]]
            if saved == nil {
                try store.forEachDisplayFix(record.id) { fix, date, segment, _ in
                    if samples.count == segment { samples.append([]) }
                    samples[segment].append(.init(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude,
                                                   date: date, elevation: fix.altitude,
                                                   verticalAccuracy: fix.verticalAccuracy))
                }
                lines = samples.map { $0.map(\.coordinate) }
            } else {
                lines = try store.segments(for: record.id)
            }
            guard value.trackHash == HikingLocalPublication.digest(lines) else {
                try review(L10n.ui("轨迹或活动版本已变化，请重新预览。"))
                return
            }
            if value.phase == .waitingSync, let input = value.input, input.destinationId == nil {
                // Match only the visible track. A transport failure leaves the intent queued.
                let match = try await HikingQuickPublication.candidate(api: api, path: PublicationPath(lines), input: input)
                guard active() else { return }
                if let match, value.bindDestination(match) {
                    // Continue with the matched destination.
                } else if value.allowUnassigned == true {
                    value.phase = .prepared
                    value.issue = nil
                } else {
                    value.needsDestination = true
                    try review(L10n.ui("未找到明确匹配的地点，请选择所属地点后发布。"))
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
            guard let fields = value.input, fields.destinationId != nil || value.allowUnassigned == true else { throw DestinationAPIError.response }
            let local = try HikingLocalPublication(record: record, session: session, lines: lines, state: state)
            let preview = try local.preview(fields)
            guard value.scope == HikingPublicationScope(preview) else {
                try review(L10n.ui("公开范围已变化，请重新核对照片和标记。"))
                return
            }
            if value.phase == .waitingSync {
                value.phase = .prepared
                value.issue = nil
                try persist(value)
            }
            let package: RouteClientPackage
            if let saved {
                package = saved
            } else {
                let photos = local.photos.reduce(into: [UUID: URL]()) { $0[$1.id] = $1.localURL }
                package = try await .build(key: value.key, folder: folder, input: fields, preview: preview,
                                           previous: value.previous, revision: state.serverRevision, samples: samples,
                                           photos: photos, approvedHashes: value.approvedPhotoHashes ?? [:])
            }
            guard active() else { return }
            guard let latest = cloud.activityState(for: record), latest.localRevision == revision,
                  latest.serverRevision == state.serverRevision, !latest.deleted, !latest.hasConflict else {
                try review(L10n.ui("待发布记录已变化，请重新核对。"))
                return
            }
            value.hasAttemptedSubmission = true
            try persist(value)
            let response = try await api.commitRoute(package, active: {
                guard active(), let state = cloud.activityState(for: record) else { return false }
                return state.localRevision == revision && !state.deleted && !state.hasConflict
            }, progress: { uploaded, total in
                if active() {
                    value.phase = uploaded == total ? .uncertain : .prepared
                    value.fileCount = total
                    value.uploadedFiles = uploaded
                    self.intents[id] = value
                }
            })
            guard active() else { return }
            try await complete(response, for: value, api: api)
        } else if value.phase == .cancelling {
            if value.makePrivate == true {
                if let route = value.result {
                    try await api.setActivityVisibility(route, activity: id, isPublic: false, key: value.key)
                } else {
                    try await api.makePrivateByKey(value.key)
                }
                guard active() else { return }
                let files = HikingRoutePublicationFiles(accountID: value.account, activityID: id)
                if var draft = try files.read() {
                    draft.submission = nil
                    draft.published?.withdrawn = true
                    try files.write(draft)
                }
                try remove(id)
                try? FileManager.default.removeItem(at: api.packageFolder(value.key))
                return
            }
            do {
                try await api.cancelPublication(key: value.key)
                if active() {
                    try remove(id)
                    try? FileManager.default.removeItem(at: api.packageFolder(value.key))
                }
            } catch DestinationAPIError.http(409, _) {
                let result = try await api.publicationReceipt(value.key)
                guard active() else { return }
                try await complete(result, for: value, api: api)
            }
        }
    }

    private func complete(_ route: HikingPublishedRoute, for intent: HikingPublicationIntent, api: DestinationAPI) async throws {
        let files = HikingRoutePublicationFiles(accountID: intent.account, activityID: intent.activityID)
        var draft = try files.read() ?? HikingRoutePublicationDraft()
        draft.lastPreviewID = nil
        draft.submission = nil
        draft.published = .init(routeID: route.id, versionID: route.versionId, versionNo: route.versionNo)
        try files.write(draft)
        if intent.phase == .cancelling {
            var value = intent
            value.phase = .publishedBeforeCancel
            value.result = draft.published
            try persist(value)
            completion += 1
        } else {
            try remove(intent.activityID)
        }
        try? FileManager.default.removeItem(at: api.packageFolder(intent.key))
        await HikingCatalogSync.shared.published(server: api.baseURL)
    }

    private static func requiresLocalRepair(_ error: Error) -> Bool {
        guard let fileError = error as? HikingOSSFileError else { return false }
        switch fileError {
        case .corruptFile, .unsupportedPhoto, .unavailable: return true
        default: return false
        }
    }
}
