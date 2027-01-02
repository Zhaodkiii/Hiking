import AudioToolbox
import SwiftUI
import UserNotifications

@MainActor @Observable
final class NoticeSession {
    let account: Int64
    let scope: String
    let db: NoticeDatabase
    let transport: NoticeTransport
    let permissions: NoticePermissions
    var alive = true
    var restored = false
    var online = false
    var permission = "unknown"
    var capabilities: NoticeValue = [:]
    var binding = ""
    var revokeHandle = ""
    enum RegistrationPhase { case pending, connected, unavailable }
    var registrationPhase: RegistrationPhase {
        switch endpointState {
        case "正在登记设备", "等待设备令牌", "等待登记": .pending
        case "已连接": .connected
        default: .unavailable
        }
    }
    var endpointState = "等待登记"
    var diagnostics: NoticeValue = .null
    var entries = [NoticeValue]()
    var counters: NoticeValue = .null
    private var countersConfirmed = false
    var prefs: NoticeValue = [:] {
        didSet {
            guard hub.current === self else { return }
            if !prefs["in_app_banner"].bool(true) || quiet(at: .now)
                || (oldValue["in_app_detail"].bool() && !prefs["in_app_detail"].bool()) {
                hub.clearBanners()
            }
        }
    }
    var devices: [NoticeValue] = []
    var preferenceRevision = ""
    var reminders: [NoticeValue] = []
    var alarms = Set<String>()
    var scheduled = Set<String>()
    var hasOlder = false
    var syncing = false
    var failed = false
    var pendingCount = 0
    var queueMessage: String?
    var failedAction: NoticeValue?
    var resolving = false
    var preferenceConflict: NoticeValue?
    var undo: NoticeValue?
    var verified: Date?
    var hub: NoticeHub { NoticeHub.shared }
    var allowed: Bool { ["authorized", "provisional", "ephemeral"].contains(permission) }
    var notices: [ServiceNotice] { entries.compactMap(ServiceNotice.init) }
    var pendingIDs = Set<String>()
    var seenEvents = Set<String>()

    @ObservationIgnored var registeredDigest = ""
    @ObservationIgnored var registrationFlight: (id: UUID, digest: String, explicit: Bool)?
    var registeredAt = Date.distantPast
    @ObservationIgnored var explicitPending = false
    @ObservationIgnored var lastRemindersFetch = Date.distantPast
    @ObservationIgnored var reminderLoading = false
    @ObservationIgnored var repeatReminders = false
    @ObservationIgnored private var remindersDirty = false
    @ObservationIgnored var subscription: Task<Void, Never>?
    @ObservationIgnored var tokenDeadline: Task<Void, Never>?
    @ObservationIgnored var retryCount = 0
    @ObservationIgnored var delayed: Task<Void, Never>?
    @ObservationIgnored var alarmJob: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var repeatFlush = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored var refreshingPreferences = false
    @ObservationIgnored var preferenceWindow = RefreshWindow(seconds: 1800)
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
    @ObservationIgnored private var readBadgeTask: Task<Void, Never>?
    @ObservationIgnored private var readWatermarks: [String: Int64] = [:]
    @ObservationIgnored private var pageLimit = 90

    init(
        account: Int64, scope: String, db: NoticeDatabase, transport: NoticeTransport,
        permissions: NoticePermissions = .live
    ) {
        self.account = account
        self.scope = scope
        self.db = db
        self.transport = transport
        self.permissions = permissions
    }

    func retire() {
        alive = false
        delayed?.cancel()
        retry?.cancel()
        subscription?.cancel()
        tokenDeadline?.cancel()
        badgeTask?.cancel()
        readBadgeTask?.cancel()
        alarmJob?.cancel()
        entries.removeAll()
        devices.removeAll()
        reminders.removeAll()
        counters = .null
    }
    func restore() async {
        do {
            let endpoint = try await db.get("binding")
            binding = endpoint["binding_rev"].text
            revokeHandle = endpoint["revoke_handle"].text
            let failure = try await db.get("failedAction")
            if failure != .null { failedAction = failure }
            counters = try await db.get("counters")
            let saved = try await db.get("prefs")
            prefs = saved["values"]
            preferenceRevision = saved["revision"].text
            reminders = try await db.get("reminders").values
            alarms = Set(try await db.get("alarms").values.map(\.text))
            if let date = try? ChatWire.date(try await db.get("verified").text) { verified = date }
            try await reloadCache()
        } catch { failed = true }
        restored = true
    }

    func request(_ op: NoticeCommand) async throws -> NoticeValue {
        guard alive else { throw CancellationError() }
        guard online else { throw URLError(.notConnectedToInternet) }
        let result = try await transport.send(op)
        guard alive else { throw CancellationError() }
        return result
    }

    func reloadCache() async throws {
        let page = try await db.recent(pageLimit)
        let more = try await db.get("older")
        let queued = try await db.pending()
        guard alive else { return }
        entries = page
        pendingIDs = Set(queued.filter { $0.path == "read/" }.flatMap { $0.body?["ids"].values.map(\.text) ?? [] })
        pendingCount = queued.filter { $0.path != "events/" }.count
        for command in queued where command.path == "preferences/" {
            guard let changes = command.body?["changes"].fields else { continue }
            for (key, change) in changes {
                if change == .flag(false) || change == "generic" || (key == "quiet" && change["enabled"].bool()) {
                    prefs[key] = change
                }
                if key == "topics" {
                    for (topic, value) in change.fields where value == .flag(false) { prefs[key][topic] = value }
                }
            }
        }
        hasOlder = pageLimit < 2000 && (!more.text.isEmpty || page.count == pageLimit)
    }

    func refresh(force: Bool = false, older: Bool = false, retainedConnection: Bool = false) async {
        guard alive, online, restored else { return }
        guard !syncing else {
            dirty = dirty || force
            return
        }
        let age = Date.now.timeIntervalSince(verified ?? .distantPast)
        if countersConfirmed && !force && !older && !failed && age >= 0 && age < (retainedConnection ? 30 : 3) { return }
        syncing = true
        defer {
            syncing = false
            if dirty {
                dirty = false
                Task { await refresh(force: true) }
            }
        }
        do {
            if older {
                let cached = try await db.recent(pageLimit + 30)
                if cached.count > entries.count && pageLimit < 2000 {
                    pageLimit = min(2000, pageLimit + 30)
                    try await reloadCache()
                    return
                }
            }
            var cursor = try await db.get(older ? "older" : "delta").text
            if older && cursor.isEmpty {
                hasOlder = false
                return
            }
            var mode = cursor.isEmpty ? "bootstrap" : older ? "older" : "delta"
            var restarted = false
            var visited = Set<String>()
            while alive {
                var body: NoticeValue = ["mode": .string(mode), "page_size": .number(30)]
                if !cursor.isEmpty { body["cursor"] = .string(cursor) }
                let page: NoticeValue
                do {
                    page = try await request(.init("sync/", "POST", body))
                } catch let failure as NoticeFailure where failure.status == 410 && !restarted {
                    pageLimit = 90
                    mode = "bootstrap"
                    cursor = ""
                    restarted = true
                    continue
                }
                let next = page["next_cursor"].text
                if page["has_more"].bool() && (next == cursor || !visited.insert(next).inserted) {
                    throw DestinationAPIError.response
                }
                try await db.merge(page, mode: mode)
                await applyCounters(page["counters"])
                if mode == "older" { pageLimit = min(2000, pageLimit + 30) }
                try await reloadCache()
                if !page["has_more"].bool() || mode != "delta" { break }
                cursor = next
            }
            verified = Date()
            try await db.put("verified", .string(Date.now.ISO8601Format()))
            failed = false
        } catch is CancellationError {} catch { failed = true }
    }

    func changeHint(reminders: Bool = false) {
        guard alive else { return }
        remindersDirty = remindersDirty || reminders
        delayed?.cancel()
        delayed = Task {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            await refresh(force: true)
            if remindersDirty && !Task.isCancelled {
                await reschedule(force: true)
                if !Task.isCancelled { remindersDirty = false }
            }
        }
    }

    func reconcileRead(room: String, through: Int64) {
        guard alive, online, through > 0 else { return }
        readWatermarks[room] = max(through, readWatermarks[room] ?? 0)
        guard readBadgeTask == nil else { return }
        readBadgeTask = Task {
            defer { readBadgeTask = nil }
            while alive && online && !readWatermarks.isEmpty {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                let batch = readWatermarks
                readWatermarks.removeAll()
                await syncBadge()
                for (room, seq) in batch where alive { await clearRead(room: room, through: seq) }
            }
        }
    }
    func syncBadge() async {
        if let data = try? await request(.init("counters/")) { await applyCounters(data) }
    }
    func applyCounters(_ value: NoticeValue) async {
        guard alive, let rev = Int64(value["counter_rev"].text), rev >= counters["counter_rev"].integer,
            !value["chat_main"].text.isEmpty, value["chat_main"].integer >= 0
        else { return }
        countersConfirmed = true
        if value != counters {
            counters = value
            try? await db.put("counters", value)
        }
        updateIcon()
    }
    var iconCount: Int {
        prefs["badge_enabled"].bool(true) && capabilities["badge"].text == "enabled" ? counters["chat_main"].integer : 0
    }
    // A persisted zero can predate every card received while the app was closed.
    // Only a checked server snapshot can invalidate those cards or lower the icon.
    nonisolated static func canApplyBadge(confirmed: Bool, revision: Int64, delivered: Int64?) -> Bool {
        confirmed && revision >= (delivered ?? 0)
    }

    func updateIcon() {
        guard alive else { return }
        let previous = badgeTask
        badgeTask = Task {
            await previous?.value
            guard alive && !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            if !prefs["badge_enabled"].bool(true) {
                try? await center.setBadgeCount(0)
            }
            guard alive, countersConfirmed, counters != .null else { return }
            let all = await center.deliveredNotifications()
            guard alive, !Task.isCancelled, let rev = Int64(counters["counter_rev"].text) else { return }
            var newest: Int64?
            var stale = [String]()
            for item in all {
                let request = item.request
                let info = request.content.userInfo
                guard let event = info["event_ref"] as? String else { continue }
                let local = !(request.trigger is UNPushNotificationTrigger)
                let expected = local ? scope : binding
                guard !expected.isEmpty else { continue }
                if info["binding_rev"] as? String != expected || seenEvents.contains(event) {
                    stale.append(request.identifier)
                    continue
                }
                guard !local else { continue }
                let remote = (info["counter_rev"] as? String).flatMap(Int64.init)
                if let remote { newest = max(newest ?? 0, remote) }
                if ["HK_CHAT", "HK_READ"].contains(request.content.categoryIdentifier),
                    Self.canApplyBadge(confirmed: countersConfirmed, revision: rev, delivered: remote),
                    counters["chat_main"].integer == 0, counters["requests"].integer == 0 {
                    stale.append(request.identifier)
                }
            }
            center.removeDeliveredNotifications(withIdentifiers: stale)
            if prefs["badge_enabled"].bool(true), capabilities["badge"].text == "enabled",
                Self.canApplyBadge(confirmed: countersConfirmed, revision: rev, delivered: newest) {
                try? await center.setBadgeCount(iconCount)
            }
        }
    }

    func submit(_ op: NoticeCommand) async {
        do {
            try await db.enqueue(op)
            try await reloadCache()
            await flush()
        } catch { queueMessage = L10n.ui("操作未保存，请检查可用空间并重试") }
    }
    func clearFailedAction() async {
        failedAction = nil
        try? await db.put("failedAction", .null)
    }
    private func recordFailure(_ command: NoticeCommand, reason: String) async {
        let info: NoticeValue = ["message": .string(reason), "route_ref": .string(command.routeRef ?? "")]
        failedAction = info
        try? await db.put("failedAction", info)
        if alive { hub.message = reason }
    }
    @ObservationIgnored private var detailEpoch = UUID()

    func cancelDetailRoutes() {
        detailEpoch = UUID()
        resolving = false
        let cutoff = Date.now
        Task { try? await db.discardDetailRoutes(through: cutoff) }
    }

    func recordInboxOpen(id: String, event: String, at time: Date) async throws {
        guard alive, UUID(uuidString: event) != nil else { return }
        seenEvents.insert(event)
        _ = try await db.claim("show:" + binding + ":" + event)
        try await db.discardDetailRoutes(through: time)
        let item: NoticeValue = [
            "event_id": .string(id), "ref": .string(event), "kind": "opened",
            "at": .string(time.ISO8601Format()),
        ]
        try await db.transfer(NoticeCommand("events/", "POST", ["items": .list([item])], id: id),
                              unique: "open:" + binding + ":" + event)
        if online { Task { await flush() } }
    }

    func flush() async {
        guard alive, online else { return }
        guard !flushing else {
            repeatFlush = true
            return
        }
        flushing = true
        defer {
            flushing = false
            if repeatFlush {
                repeatFlush = false
                Task { await flush() }
            }
        }
        do {
            let epoch = detailEpoch
            let queue = try await db.pending()
            guard !queue.isEmpty else {
                pendingCount = 0
                return
            }
            let latestRoute = queue.last { $0.path == "resolve/" }?.id
            var postponed = false
            for var op in queue {
                guard alive else { return }
                // Opening the page takes priority. Metrics must never produce an
                // action failure banner or delay this batch's navigation.
                if op.path == "events/" { continue }
                if op.path == "resolve/" && (op.id != latestRoute || epoch != detailEpoch) {
                    try await db.remove(op.id)
                    continue
                }
                do {
                    if op.path == "preferences/", op.revision == nil {
                        if preferenceRevision.isEmpty { await refreshPreferences() }
                        guard !preferenceRevision.isEmpty else { throw URLError(.cannotConnectToHost) }
                        op.revision = preferenceRevision
                        try await db.replace(op)
                    }
                    if op.path == "resolve/" { resolving = true }
                    defer { if op.path == "resolve/" { resolving = false } }
                    let response = try await request(op)
                    if op.path == "resolve/" {
                        guard try await db.containsCommand(op.id), epoch == detailEpoch, alive else { continue }
                    }
                    switch op.path {
                    case "resolve/":
                        if !op.eventRef.isEmpty { track("route_ok", op.eventRef) }
                        open(response)
                    case "actions/":
                        if response["result"].text == "failed" {
                            await recordFailure(op, reason: L10n.ui("快捷操作失败，请进入会话查看"))
                        } else if ["pending", "accepted", "processing"].contains(response["result"].text),
                            UUID(uuidString: response["operation_id"].text) != nil
                        {
                            var poll = NoticeCommand("actions/\(response["operation_id"].text)/")
                            poll.routeRef = op.routeRef
                            try await db.enqueue(poll)
                            repeatFlush = true
                        }
                    case "preferences/": await acceptPreferences(response)
                    default:
                        if op.path.hasPrefix("actions/") {
                            if ["pending", "accepted", "processing"].contains(response["result"].text) {
                                throw URLError(.timedOut)
                            }
                            if response["result"].text == "failed" { await recordFailure(op, reason: L10n.ui("快捷操作未完成，请回到原会话")) }
                        }
                        if op.path.hasPrefix("consents/") { await refreshPreferences() }
                    }
                    await applyCounters(response["counters"])
                    try await db.remove(op.id)
                } catch let fault as NoticeFailure where !fault.retryable && fault.status != 401 {
                    if op.path == "preferences/" || op.path.hasPrefix("consents/") {
                        try await db.remove(op.id)
                        await refreshPreferences()
                        if op.path == "preferences/", [409, 412].contains(fault.status),
                            let changes = op.body?["changes"]
                        {
                            preferenceConflict = changes
                            queueMessage = L10n.ui("其他设备已更改设置，请核对后选择")
                        } else {
                            queueMessage = L10n.ui("未能保存，已重新检查云端设置")
                        }
                        continue
                    } else if op.path.hasPrefix("actions/") {
                        let label = op.body?["action"].text == "reply" ? L10n.ui("快捷回复未发送") : L10n.ui("快捷操作未完成")
                        await recordFailure(op, reason: label + (fault.status == 410 ? L10n.ui("，此通知已过期") : L10n.ui("，请检查当前会话权限")))
                    } else if op.path == "resolve/" {
                        guard try await db.containsCommand(op.id), epoch == detailEpoch, alive else { continue }
                        if !op.eventRef.isEmpty { track("route_failed", op.eventRef) }
                        hub.message = L10n.ui("通知已失效或没有访问权限")
                        hub.link = NoticeLink(kind: "center", target: "")
                    } else {
                        queueMessage = L10n.ui("操作已失效，请打开最新详情")
                        hub.message = queueMessage
                    }
                    try await db.remove(op.id)
                } catch is CancellationError {
                    return
                } catch {
                    postponed = true
                }
            }
            var retryMetrics = false
            for event in queue where event.path == "events/" && alive && online {
                if event.expires > Date() {
                    do { _ = try await request(event) }
                    catch let fault as NoticeFailure where !fault.retryable && fault.status != 401 {
                        // A permanent rejection must not block later opens.
                    } catch {
                        retryMetrics = true
                        continue
                    }
                }
                try await db.remove(event.id)
            }
            if retryMetrics && alive {
                retry?.cancel()
                retry = Task {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    await flush()
                }
            }
            try await reloadCache()
            if postponed { throw URLError(.timedOut) }
            if queue.contains(where: { $0.path != "events/" }) { changeHint() }
        } catch {
            queueMessage = L10n.ui("有操作等待同步，联网后将重试")
            retry?.cancel()
            retry = Task {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                await flush()
            }
        }
    }

    func resolve(_ route: String, eventRef: String = "") async {
        guard NoticeCard.valid(route), online else {
            hub.message = L10n.ui("请联网后再打开详情")
            return
        }
        let command = NoticeCommand(
            "resolve/", "POST",
            [
                "route_ref": .string(route), "intent": "open",
                "installation_id": .string(NoticeHub.installation),
            ], expires: .now.addingTimeInterval(600), eventRef: eventRef)
        do {
            try await db.transfer(command, unique: nil)
            await flush()
        } catch { hub.message = L10n.ui("暂时无法打开，请重试") }
    }
    func open(_ data: NoticeValue) {
        let target = data["target"]
        let kind = target["kind"].text
        let id = target["id"].text
        let kinds = [
            "chat", "requests", "plan", "approval", "invite", "trail", "profile", "route", "service", "settings",
        ]
        guard alive, kinds.contains(kind), ["settings", "requests"].contains(kind) || NoticeCard.valid(id) else {
            hub.message = L10n.ui("暂无可访问的详情")
            hub.link = NoticeLink(kind: "center", target: "")
            return
        }
        hub.link = NoticeLink(
            kind: kind, target: id, anchor: data["anchor"]["message_ref"].text,
            notice: data["anchor"]["notice_id"].text, published: Int64(data["anchor"]["publish_seq"].text))
    }
    func track(_ kind: String, _ ref: String) {
        guard alive, UUID(uuidString: ref) != nil else { return }
        let item: NoticeValue = [
            "event_id": .string(UUID().uuidString.lowercased()), "ref": .string(ref),
            "kind": .string(kind), "at": .string(Date.now.ISO8601Format()),
        ]
        let op = NoticeCommand("events/", "POST", ["items": .list([item])])
        if online {
            Task { _ = try? await request(op) }
        } else if kind == "opened" || kind == "action_started" {
            // The cold-launch mailbox can be drained before account validation.
            // Keep the original time and event ID in this account's encrypted queue.
            Task {
                guard alive else { return }
                try? await db.enqueue(op)
                if online { await flush() }
            }
        }
    }

    func accepts(_ card: NoticeCard) -> Bool {
        alive && restored && card.expires > Date() && card.binding == (card.local ? scope : binding)
    }
    func present(event: String, route: String, room: String?, claim: Bool, scene: String) async {
        guard alive, hub.active, !seenEvents.contains(event), NoticeCard.valid(event), NoticeCard.valid(route),
            (try? await db.claim("show:" + binding + ":" + event)) == true, alive, !seenEvents.contains(event)
        else { return }
        let visible = room != nil && hub.visibleRoom == room
        let show = !visible && !hub.recording && !quiet(at: .now) && prefs["in_app_banner"].bool(true)
        if claim && !binding.isEmpty {
            let body: NoticeValue = [
                "events": .list([.string(event)]), "foreground_epoch": .string(binding),
                "presentation": visible ? "visible" : show ? "banner" : "inbox",
            ]
            Task { _ = try? await request(.init("claims/", "POST", body)) }
        }
        changeHint(reminders: scene.hasPrefix("plan."))
        guard show else { return }
        let title: String
        if !prefs["in_app_detail"].bool() {
            title = L10n.ui("徒步有新消息", L10n.appName)
        } else if scene.hasPrefix("plan.") {
            title = L10n.ui("行程有更新，点按查看")
        } else if scene == "im.mention" {
            title = L10n.ui("有人在会话中提到了你")
        } else if scene.hasPrefix("outing.") {
            title = L10n.ui("同行邀请有更新")
        } else {
            title = L10n.ui("徒步有新消息", L10n.appName)
        }
        hub.offer(.init(group: room ?? event, id: event, route: route, title: title,
                        opensInbox: scene.hasPrefix("im.") && scene != "im.request")) { [weak self] in
            guard let self, alive else { return }
            if prefs["in_app_haptic"].bool() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if prefs["in_app_sound"].bool() { AudioServicesPlaySystemSound(1007) }
        }
    }
}

extension NoticeSession {
    func stopEndpoint() {
        registeredDigest = ""
        registrationFlight = nil
        explicitPending = false
        tokenDeadline?.cancel()
        tokenDeadline = nil
        binding = ""
        revokeHandle = ""
        subscription?.cancel()
        endpointState = "此设备提醒已停用"
        hub.clearBanners()
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        Task {
            try? await db.put("binding", .null)
            try? await db.put("registration", .null)
            try? await center.setBadgeCount(0)
            await checkDevice()
        }
    }

    private func inspect(_ ref: String) async throws -> NoticeValue {
        try await request(
            .init(
                "resolve/", "POST",
                [
                    "route_ref": .string(ref), "intent": "inspect",
                    "installation_id": .string(NoticeHub.installation),
                ]))
    }
    func acceptForeground(_ card: NoticeCard) async {
        guard accepts(card) else { return }
        changeHint(reminders: true)
        var room: String?
        if !card.local, hub.visibleRoom != nil {
            // An APNs packet intentionally lacks any business IDs. When in a
            // conversation, be silent until we have proved it belongs elsewhere.
            guard let data = try? await inspect(card.route), alive, hub.active else { return }
            if data["target"]["kind"].text == "chat" { room = data["target"]["id"].text }
        }
        await present(event: card.event, route: card.route, room: room, claim: false, scene: card.opensInbox ? "im.chat" : "")
    }
    func clearRead(room: String, through: Int64) async {
        let center = UNUserNotificationCenter.current()
        let all = await center.deliveredNotifications()
        var ids: [String] = []
        for entry in all {
            guard alive && online else { return }
            let request = entry.request
            guard ["HK_CHAT", "HK_READ"].contains(request.content.categoryIdentifier),
                let card = NoticeCard(
                    request.content.userInfo, category: request.content.categoryIdentifier, local: false),
                accepts(card)
            else { continue }
            do {
                let result = try await inspect(card.route)
                guard result["target"]["kind"].text == "chat", result["target"]["id"].text == room,
                    let seq = Int64(result["anchor"]["publish_seq"].text), seq <= through
                else { continue }
                ids.append(request.identifier)
            } catch let failure as NoticeFailure where [404, 410].contains(failure.status) {
                ids.append(request.identifier)
            } catch {}
        }
        if alive { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
}
