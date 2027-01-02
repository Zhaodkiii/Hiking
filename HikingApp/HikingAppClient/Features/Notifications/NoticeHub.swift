import SwiftUI
import UserNotifications

nonisolated struct NoticeLink: Hashable, Identifiable, Sendable {
    var id = UUID()
    let kind: String
    let target: String
    var anchor = ""
    var notice = ""
    var published: Int64? = nil
}

nonisolated struct NoticeCard: Equatable, Sendable {
    let event: String
    let route: String
    let binding: String
    let action: String
    let expires: Date
    let category: String
    let local: Bool

    init?(_ info: [AnyHashable: Any], category: String, local: Bool, now: Date = .now) {
        guard info["v"] as? Int == 1, ["HK_OPEN", "HK_CHAT", "HK_READ"].contains(category),
            let raw = info["expires_at"] as? NSNumber, raw.doubleValue > now.timeIntervalSince1970,
            let event = info["event_ref"] as? String, let route = info["route_ref"] as? String,
            let epoch = info["binding_rev"] as? String, !epoch.isEmpty,
            Self.valid(event), Self.valid(route) || (local && route.hasPrefix("reminder.") && route.utf8.count <= 4096)
        else { return nil }
        self.route = route
        self.event = event
        binding = epoch
        action = info["action_ref"] as? String ?? ""
        self.expires = Date(timeIntervalSince1970: raw.doubleValue)
        self.category = category
        self.local = local
        if category != "HK_OPEN" && (!Self.valid(action) || local) { return nil }
    }
    static func valid(_ ref: String) -> Bool {
        (8...128).contains(ref.utf8.count)
            && ref.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
            }
    }
    var opensInbox: Bool { category == "HK_CHAT" || category == "HK_READ" }

    func command(action identifier: String, input: String?, now: Date = .now) -> NoticeCommand? {
        let deadline = min(expires, now.addingTimeInterval(900))
        guard deadline > now else { return nil }
        switch identifier {
        case UNNotificationDefaultActionIdentifier:
            if opensInbox {
                // Local intent only. Never enqueue a room route, read receipt or action.
                return NoticeCommand("inbox/", "POST", expires: deadline)
            }
            return NoticeCommand(
                "resolve/", "POST", ["route_ref": .string(route), "intent": "open"],
                expires: min(deadline, now.addingTimeInterval(600)))
        case "HK_REPLY" where category == "HK_CHAT":
            guard let text = input?.trimmingCharacters(in: .whitespacesAndNewlines),
                (1...500).contains(text.count)
            else { return nil }
            let key = UUID().uuidString.lowercased()
            return NoticeCommand(
                "actions/", "POST",
                [
                    "action": "reply", "action_ref": .string(action),
                    "client_message_id": .string(key), "text": .string(text),
                ], id: key, expires: deadline)
        case "HK_MARK" where category != "HK_OPEN":
            return NoticeCommand(
                "actions/", "POST", ["action": "read", "action_ref": .string(action)], expires: deadline)
        default: return nil
        }
    }
}

extension HikingTransferAppDelegate: UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // A location wake may have no SwiftUI scene. Scene-based apps cannot
        // depend on the deprecated launchOptions[.location] key.
        if RecordingRecovery.hasArmedDraft, NSClassFromString("XCTestCase") == nil {
            _ = HikingRecordingSession.shared
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reply = UNTextInputNotificationAction(
            identifier: "HK_REPLY", title: L10n.ui("回复"),
            options: [.authenticationRequired], textInputButtonTitle: L10n.ui("发送"), textInputPlaceholder: L10n.ui("输入消息"))
        let read = UNNotificationAction(identifier: "HK_MARK", title: L10n.ui("标为已读"), options: [.authenticationRequired])
        let categories = [("HK_OPEN", [UNNotificationAction]()), ("HK_CHAT", [reply, read]), ("HK_READ", [read])]
        center.setNotificationCategories(
            Set(
                categories.map {
                    UNNotificationCategory(
                        identifier: $0.0, actions: $0.1, intentIdentifiers: [], options: [.customDismissAction])
                }))
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        NoticeHub.shared.registered(token)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NoticeHub.shared.current?.registrationFailed()
    }
    // The async protocol bridge can finish on a cooperative executor. UIKit
    // synchronously snapshots the scene on completion of a notification tap.
    // Extract immutable input here, then finish exactly once on the main actor.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        let request = notification.request
        let card = NoticeCard(
            request.content.userInfo, category: request.content.categoryIdentifier,
            local: !(request.trigger is UNPushNotificationTrigger))
        Task { @MainActor in
            guard let card else { completion([]); return }
            let options = await NoticeHub.shared.foreground(card)
            completion(options)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completion: @escaping @Sendable () -> Void
    ) {
        let request = response.notification.request
        let card = NoticeCard(
            request.content.userInfo, category: request.content.categoryIdentifier,
            local: !(request.trigger is UNPushNotificationTrigger))
        let identifier = response.actionIdentifier
        let input = (response as? UNTextInputNotificationResponse)?.userText
        Self.finishResponse(card, identifier: identifier, input: input, completion: completion)
    }

    nonisolated static func finishResponse(
        _ card: NoticeCard?, identifier: String, input: String?, completion: @escaping @Sendable () -> Void
    ) {
        Task { @MainActor in
            defer { completion() }
            guard let card else {
                NoticeHub.shared.message = L10n.ui("通知已过期，请查看最新消息")
                return
            }
            await NoticeHub.shared.respond(card, identifier: identifier, input: input)
        }
    }
}

@MainActor @Observable
final class NoticeHub {
    static let shared = NoticeHub()
    #if DEBUG
        static let environment = "sandbox"
    #else
        static let environment = "production"
    #endif
    static var installation: String { SupportSystemInfo.shared.installationDeviceID }
    @ObservationIgnored weak var app: AppContainer?
    var current: NoticeSession?
    @ObservationIgnored private var restoring: Task<Void, Never>?
    private var feedback: NotificationAssemblyProduct { NotificationAssembly.live }
    private static let foreground = "notice.foreground"
    private static let status = "notice.status"

    var message: String? {
        get {
            guard let shown = feedback.notificationStore.currentMessage, shown.source == Self.status else { return nil }
            return shown.message
        }
        set {
            guard let newValue else {
                feedback.notificationStore.dismiss(source: Self.status)
                return
            }
            feedback.notificationClient.publish(.init(
                message: newValue, level: .warning, presentation: .banner, source: Self.status,
                autoDismissAfter: 6, coalescingKey: Self.status))
        }
    }
    var link: NoticeLink?
    var focus: NoticeLink?
    private(set) var inboxTap: UUID?

    @ObservationIgnored private var lastTap: (event: String, at: Date)?

    func prepareInboxTap(_ card: NoticeCard) {
        guard card.opensInbox, card.expires > Date() else { return }
        // Repeated system callbacks must not reset a list the user has already left.
        if let lastTap, lastTap.event == card.event, Date().timeIntervalSince(lastTap.at) < 10 { return }
        lastTap = (card.event, Date())
        requestInbox()
    }

    private func requestInbox() {
        link = nil
        focus = nil
        inboxTap = UUID()
        current?.cancelDetailRoutes()
    }

    func consumeInboxTap() { inboxTap = nil }

    func tapBanner(_ item: NoticeBanner) {
        dismissBanner(item.id)
        guard let service = current, service.alive else { return }
        service.track("opened", item.id)
        if item.opensInbox {
            requestInbox()
        } else {
            Task { await service.resolve(item.route, eventRef: item.id) }
        }
    }

    var banner: (id: String, title: String)? {
        guard let item = feedback.notificationStore.currentBanner, item.source == Self.foreground else { return nil }
        return (item.dedupeKey, item.message)
    }

    func offer(_ new: NoticeBanner, onPresent: (@MainActor @Sendable () -> Void)? = nil) {
        guard active, !recording, visibleRoom != new.group, new.expires > Date() else { return }
        let owner = current
        feedback.notificationClient.publish(.init(
            message: new.title, level: .info, presentation: .banner,
            dedupeKey: new.id, source: Self.foreground, autoDismissAfter: 4,
            expiresAt: new.expires, coalescingKey: "notice.room." + new.group,
            onPresent: { [weak owner] in
                owner?.track("foreground_presented", new.id)
                onPresent?()
            },
            onTap: { [weak self, weak owner] in
                guard let self, let owner, owner === self.current, new.expires > Date() else { return }
                self.tapBanner(new)
            }))
    }

    func dismissBanner(_ id: String) {
        feedback.notificationStore.dismiss(source: Self.foreground, dedupeKey: id)
    }

    func clearBanners() {
        feedback.notificationStore.dismiss(source: Self.foreground)
    }
    var recording = false {
        didSet { if recording { clearBanners() } }
    }
    var visibleRoom: String? {
        didSet {
            if let visibleRoom { feedback.notificationStore.dismiss(coalescingKey: "notice.room." + visibleRoom) }
        }
    }
    var active = false {
        didSet { if !active { clearBanners() } }
    }
    @ObservationIgnored var token = Data()
    private var identity = ""
    private var lifecycle = UUID()
    private let mailbox = NoticeDatabase(
        folder: URL.applicationSupportDirectory
            .appending(path: "NotificationMail/\(NoticeHub.environment)/install", directoryHint: .isDirectory))

    func registered(_ data: Data) {
        guard !data.isEmpty else { return }
        token = data
        current?.updateRegistration(explicit: current?.explicitPending == true)
    }

    func bind(api: DestinationAPI, session: UserSession?, online: Bool, foreground: Bool,
              retainedConnection: Bool = false) async {
        let request = UUID()
        lifecycle = request
        let generation = await api.tokens.sessionGeneration()
        guard lifecycle == request else { return }
        let account = session.flatMap { $0.isDeviceAccount ? nil : $0.accountID }
        let signedIn = Int(session?.signedInAt.timeIntervalSince1970 ?? 0)
        let key = account.map { "\(api.baseURL.absoluteString)|\(Self.environment)|\($0)|\(signedIn)" } ?? ""
        if key != identity || current?.transport.generation != generation && current != nil {
            logout()
            identity = key
            if let account {
                let partition = ChatDatabase.fingerprint(Data(key.utf8))
                let db = NoticeDatabase(
                    folder: URL.applicationSupportDirectory
                        .appending(path: "PushCenter/\(partition)/notifications", directoryHint: .isDirectory))
                let service = NoticeSession(
                    account: account, scope: partition, db: db,
                    transport: NoticeTransport(api: api, generation: generation))
                current = service
                restoring = Task { await service.restore() }
            }
        }
        await restoring?.value
        guard lifecycle == request else { return }
        current?.online = online
        await drainMail()
        guard lifecycle == request else { return }
        if foreground && online {
            let transport = NoticeTransport(api: api, generation: generation)
            Task { await flushRevocations(transport) }
        }
        guard let service = current else { return }
        if foreground {
            await service.inspectPermission()
            if online {
                Task { await service.refresh(retainedConnection: retainedConnection) }
                Task { await service.refreshPreferences(ifStale: true) }
                Task { await service.reschedule() }
            }
        } else {
            clearBanners()
        }
        if online { await service.flush() }
    }

    func logout() {
        guard let old = current else { return }
        restoring?.cancel()
        restoring = nil
        old.retire()
        current = nil
        identity = ""
        inboxTap = nil
        lastTap = nil
        link = nil
        focus = nil
        clearBanners()
        visibleRoom = nil
        message = nil
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
        Task {
            await old.db.erase()
            if current == nil { try? await center.setBadgeCount(0) }
            if !old.revokeHandle.isEmpty {
                let revoke = NoticeCommand(
                    "endpoints/revoke/", "POST",
                    [
                        "binding_rev": .string(old.binding),
                        "revoke_handle": .string(old.revokeHandle),
                    ], expires: .now.addingTimeInterval(7 * 86400))
                try? await mailbox.enqueue(revoke)
                await flushRevocations(old.transport)
            }
        }
    }
    private func flushRevocations(_ transport: NoticeTransport) async {
        for op in (try? await mailbox.pending()) ?? [] where op.path == "endpoints/revoke/" {
            if op.expires < Date() || op.body?["revoke_handle"].text.isEmpty == true {
                try? await mailbox.remove(op.id)
            } else if (try? await transport.send(op)) != nil {
                try? await mailbox.remove(op.id)
            }
        }
    }

    func foreground(_ card: NoticeCard) async -> UNNotificationPresentationOptions {
        guard let service = current, service.accepts(card) else { return [] }
        if !active {
            service.changeHint(reminders: true)
            return [.banner, .list, .sound, .badge]
        }
        // Do not hold the system completion callback while resolving a cold APNs hint.
        Task { await service.acceptForeground(card) }
        return []
    }

    func respond(_ card: NoticeCard, identifier: String, input: String?) async {
        if identifier == UNNotificationDismissActionIdentifier {
            if let current, current.accepts(card) { current.track("dismissed", card.event) }
            return
        }
        guard let op = card.command(action: identifier, input: input) else {
            message = L10n.ui("操作已失效或回复内容不符合要求，请打开会话重试")
            return
        }
        if op.path == "inbox/" {
            // The list always belongs to the local user. This hint contains no
            // account, room or message ID and cannot authorize a network call.
            prepareInboxTap(card)
        }
        // One durable mailbox even when a notification action launches a suspended app
        // before the account snapshot has loaded. No plaintext drafts in UserDefaults.
        do {
            let envelope: NoticeValue = [
                "binding": .string(card.binding), "local": .flag(card.local),
                "event": .string(card.event), "request": op.body ?? .null,
                "route": op.path == "inbox/" ? .null : .string(card.route),
            ]
            var mail = NoticeCommand("mail/" + op.path, "POST", envelope, id: op.id, expires: op.expires)
            mail.issuedAt = op.issuedAt
            try await mailbox.enqueue(mail)
            if op.path == "actions/", current == nil { await restoreBackgroundAction() }
            await drainMail()
            if op.path == "actions/" { await current?.flush() }
        } catch { message = L10n.ui("操作未保存，请解锁后重试") }
    }
    /// An authenticated text action can launch the process before a scene
    /// becomes active. Restrict this path to a revalidated account and epoch.
    private func restoreBackgroundAction() async {
        guard let app, UIApplication.shared.isProtectedDataAvailable else { return }
        let coordinator = app.contentDependencies.coordinator
        let store = coordinator.sessionStore
        await store.restoreIfNeeded()
        guard current == nil, !store.isSigningOut,
            case .signedIn(let owner) = store.state, !owner.isDeviceAccount,
            case .verified = await store.validate(), current == nil
        else { return }
        var api = coordinator.makeDestinationAPI(owner.accountID)
        api.cloudAllowed = { [weak store] in
            guard let store, !store.isSigningOut, case .signedIn(let active) = store.state else { return false }
            return active.accountID == owner.accountID && active.signedInAt == owner.signedInAt
        }
        await bind(api: api, session: owner, online: true, foreground: false)
    }
    private var draining = false
    private var moreMail = false
    func drainMail() async {
        guard !draining else {
            moreMail = true
            return
        }
        guard let service = current, service.restored else { return }
        draining = true
        defer {
            draining = false
            if moreMail {
                moreMail = false
                Task { await drainMail() }
            }
        }
        let pending = (try? await mailbox.pending()) ?? []
        let lastInbox = pending.last { $0.path == "mail/inbox/" && $0.body?["binding"].text == service.binding }
        for op in pending where op.path.hasPrefix("mail/") {
            guard service.alive, let data = op.body else { return }
            if op.expires < Date() {
                try? await mailbox.remove(op.id)
                message = L10n.ui("通知操作已过期")
                continue
            }
            let expected = data["local"].bool() ? service.scope : service.binding
            guard !expected.isEmpty else { continue }
            guard expected == data["binding"].text else {
                try? await mailbox.remove(op.id)
                continue
            }
            if op.path == "mail/resolve/", let lastInbox, op.issuedAt <= lastInbox.issuedAt {
                try? await mailbox.remove(op.id)
                continue
            }
            if op.path == "mail/inbox/" {
                // Mail may be replayed after relaunch. Only replay analytics;
                // never steal navigation from a user who has since picked a room.
                do {
                    try await service.recordInboxOpen(id: op.id, event: data["event"].text, at: op.issuedAt)
                    try await mailbox.remove(op.id)
                } catch { continue }
                continue
            }
            let action = op.path == "mail/actions/"
            let dedup = "action:" + data["event"].text + ":" + data["request"]["action"].text
            // Transfer to the account queue before completing the system callback.
            do {
                var body = data["request"]
                if !action { body["installation_id"] = .string(Self.installation) }
                var target = NoticeCommand(
                    action ? "actions/" : "resolve/", "POST", body, id: op.id, expires: op.expires,
                    eventRef: data["event"].text)
                target.issuedAt = op.issuedAt
                target.routeRef = data["route"].text
                try await service.db.transfer(target, unique: action ? dedup : nil)
                try await mailbox.remove(op.id)
                service.track(action ? "action_started" : "opened", data["event"].text)
                if action { await service.flush() } else { Task { await service.flush() } }
            } catch { message = L10n.ui("操作未完成，稍后重试") }
        }
    }
}

nonisolated struct NoticeBanner: Identifiable, Sendable {
    let group: String
    let expires = Date.now.addingTimeInterval(10)
    let id: String
    let route: String
    let title: String
    var opensInbox = false
}
