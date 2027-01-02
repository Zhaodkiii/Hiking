import UIKit
import UserNotifications

@MainActor struct NoticePermissions {
    var read: () async -> (String, NoticeValue)
    var request: (UNAuthorizationOptions) async throws -> Bool
    var register: () -> Void

    static let live = Self(
        read: {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            let permission: String =
                switch settings.authorizationStatus {
                case .notDetermined: "notDetermined"
                case .authorized: "authorized"
                case .denied: "denied"
                case .provisional: "provisional"
                case .ephemeral: "ephemeral"
                @unknown default: "unknown"
                }
            func status(_ setting: UNNotificationSetting) -> NoticeValue {
                switch setting {
                case .enabled: "enabled"
                case .disabled: "disabled"
                default: "unsupported"
                }
            }
            let capabilities: NoticeValue = [
                "alert": status(settings.alertSetting), "sound": status(settings.soundSetting),
                "badge": status(settings.badgeSetting), "lock_screen": status(settings.lockScreenSetting),
                "notification_center": status(settings.notificationCenterSetting),
            ]
            return (permission, capabilities)
        }, request: { try await UNUserNotificationCenter.current().requestAuthorization(options: $0) },
        register: { UIApplication.shared.registerForRemoteNotifications() })
}

extension NoticeSession {
    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    func ask() async {
        guard alive else { return }
        do {
            if permission == "notDetermined" {
                _ = try await permissions.request([.alert, .badge, .sound])
            } else if permission == "denied" {
                if let link = URL(string: UIApplication.openNotificationSettingsURLString) {
                    if !(await UIApplication.shared.open(link)) { queueMessage = L10n.ui("请前往 iOS 设置 → 通知 → 徒步", L10n.appName) }
                }
                return
            }
            await inspectPermission(force: true)
        } catch { endpointState = "未能完成授权，请重试" }
    }

    func inspectPermission(force: Bool = false) async {
        let state = await permissions.read()
        guard alive else { return }
        let old = permission
        permission = state.0
        capabilities = state.1
        if allowed && (hub.token.isEmpty || force || old != permission) {
            if tokenDeadline == nil || force {
                permissions.register()
                if hub.token.isEmpty {
                    tokenDeadline?.cancel()
                    tokenDeadline = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(10)) } catch { return }
                        guard let self, self.alive, self.allowed, self.hub.token.isEmpty else { return }
                        self.registrationFailed()
                    }
                }
            }
        }
        if !allowed || !hub.token.isEmpty {
            tokenDeadline?.cancel()
            tokenDeadline = nil
        }
        if !online && allowed {
            endpointState = "暂未连接，联网后重试"
        } else if allowed && !binding.isEmpty && !hub.token.isEmpty && !registeredDigest.isEmpty {
            endpointState = "已连接"
        }
        updateIcon()
        updateRegistration(explicit: force)
        if !allowed { await scheduleLocal() }
    }

    func updateRegistration(explicit: Bool = false, recover: Bool = true) {
        guard alive, online, permission != "unknown" else { return }
        let token = allowed ? hub.token : Data()
        if !token.isEmpty {
            tokenDeadline?.cancel()
            tokenDeadline = nil
        }
        let values = capabilities.fields.sorted { $0.key < $1.key }.map { $0.key + $0.value.text }.joined()
        let digest = ChatDatabase.fingerprint(token + Data((permission + values).utf8))
        if !allowed { explicitPending = false } else if explicit { explicitPending = true }
        let enable = explicitPending && !token.isEmpty
        if let flight = registrationFlight {
            if flight.digest == digest, flight.explicit == enable { return }
            registeredDigest = ""
        }
        if !enable && registeredDigest == digest && Date.now.timeIntervalSince(registeredAt) < 86400 { return }
        // The previous launch's local receipt cannot prove the server still owns this
        // token. Validate it once per signed-in session, coalescing duplicate callbacks.
        let flight = UUID()
        registrationFlight = (flight, digest, enable)
        subscription?.cancel()
        subscription = Task {
            defer { if registrationFlight?.id == flight { registrationFlight = nil } }
            do {
                try Task.checkCancellation()
                let defaults = UserDefaults.standard
                let key = "hk30.registrationRev"
                let rev = max(defaults.integer(forKey: key) + 1, Int(Date.now.timeIntervalSince1970 * 1000))
                defaults.set(rev, forKey: key)
                var body: NoticeValue = [
                    "permission": .string(permission), "capabilities": capabilities,
                    "registration_rev": .string(String(rev)),
                ]
                if token.isEmpty {
                    body["observed_at"] = .string(Date.now.ISO8601Format())
                    let result = try await request(.init("endpoints/current/permission/", "PATCH", body))
                    try Task.checkCancellation()
                    if !allowed || result["refresh_required"].bool() {
                        binding = ""
                        revokeHandle = ""
                        try await db.put("binding", .null)
                    }
                    try Task.checkCancellation()
                    endpointState = allowed ? "等待设备令牌" : "未开启系统通知"
                } else {
                    let info = SupportSystemInfo.shared
                    body["token_hex"] = .string(Self.hex(token))
                    body["installation_id"] = .string(NoticeHub.installation)
                    body["environment"] = .string(NoticeHub.environment)
                    body["topic"] = .string(info.bundleIdentifier)
                    body["client_build"] = .string(info.buildVersion)
                    if enable { body["explicit_enable"] = .flag(true) }
                    endpointState = "正在登记设备"
                    let result = try await request(.init("endpoints/current/", "PUT", body))
                    try Task.checkCancellation()
                    guard !result["binding_rev"].text.isEmpty, !result["revoke_handle"].text.isEmpty else {
                        throw DestinationAPIError.response
                    }
                    try await db.put("binding", result)
                    try Task.checkCancellation()
                    binding = result["binding_rev"].text
                    revokeHandle = result["revoke_handle"].text
                    endpointState = "已连接"
                    explicitPending = false
                    await hub.drainMail()
                }
                try Task.checkCancellation()
                try await db.put(
                    "registration", ["digest": .string(digest), "at": .number(Int64(Date.now.timeIntervalSince1970))])
                try Task.checkCancellation()
                registeredDigest = digest
                registeredAt = .now
                retryCount = 0
            } catch is CancellationError {} catch let fault as NoticeFailure where !fault.retryable {
                guard !Task.isCancelled else { return }
                if fault.code == "GENERATION_STALE", recover {
                    await checkDevice()
                    let latest = diagnostics["registration_rev"].integer
                    if latest > 0 && latest < Int.max {
                        UserDefaults.standard.set(latest, forKey: "hk30.registrationRev")
                        guard !Task.isCancelled else { return }
                        registrationFlight = nil
                        registeredDigest = ""
                        updateRegistration(explicit: explicit, recover: false)
                        return
                    }
                }
                if fault.code == "ENDPOINT_DISABLED" {
                    stopEndpoint()
                } else {
                    endpointState = fault.code == "REV_CONFLICT" ? "请重新验证本机登录状态" : "登记失败，请检查应用环境"
                }
            } catch {
                if !Task.isCancelled { registrationFailed() }
            }
        }
    }

    func registrationFailed() {
        guard alive else { return }
        tokenDeadline?.cancel()
        tokenDeadline = nil
        registrationFlight = nil
        registeredDigest = ""
        endpointState = "暂未连接，联网后重试"
        let delays: [Double] = [5, 30, 120, 600, 3600]
        let backoff = delays[min(retryCount, delays.count - 1)] * Double.random(in: 0.95...1.05)
        retryCount += 1
        subscription?.cancel()
        subscription = Task {
            do { try await Task.sleep(for: .seconds(backoff)) } catch { return }
            guard online && hub.active else { return }
            await inspectPermission()
        }
    }
    func checkDevice() async {
        do {
            diagnostics = try await request(.init("diagnostics/"))
            let reason = diagnostics["reason"].text
            if reason == "disabled" { endpointState = "此设备提醒已停用" }
            if ["unregistered", "expired"].contains(reason), allowed, registrationFlight == nil {
                registeredDigest = ""
                await inspectPermission()
            }
        } catch { queueMessage = L10n.ui("无法获取设备诊断，请联网后重试") }
    }
    func unregister() async {
        guard !binding.isEmpty else { return }
        _ = try? await request(.init("endpoints/current/", "DELETE", revision: binding))
    }
    func fetchDevices() async {
        do { devices = try await request(.init("devices/"))["items"].values } catch { queueMessage = L10n.ui("设备列表加载失败") }
    }
    func disableDevice(_ item: NoticeValue) async {
        let id = item["device_ref"].text
        guard NoticeCard.valid(id) else { return }
        do {
            _ = try await request(.init("devices/\(id)/", "DELETE", revision: item["revision"].text))
            await fetchDevices()
        } catch { queueMessage = L10n.ui("未能停用该设备，请刷新设备状态") }
    }
    func refreshPreferences(ifStale automatic: Bool = false) async {
        guard !refreshingPreferences else { return }
        if automatic && preferenceWindow.remaining() > 0 { return }
        refreshingPreferences = true
        defer { refreshingPreferences = false }
        if let result = try? await request(.init("preferences/")) {
            await acceptPreferences(result)
            if pendingCount > 0 { try? await reloadCache() }
        }
    }
    func acceptPreferences(_ result: NoticeValue) async {
        guard result["revision"].integer >= (Int(preferenceRevision) ?? 0), result["values"] != .null else { return }
        preferenceWindow.recordSuccess()
        let changed = prefs != result["values"]
        prefs = result["values"]
        preferenceRevision = result["revision"].text
        try? await db.put("prefs", result)
        if changed {
            updateIcon()
            await scheduleLocal()
        }
    }
    func change(_ key: String, _ value: NoticeValue) async {
        if (key == "quiet" && value["enabled"].bool()) || value == .flag(false) || value == "generic" {
            prefs[key] = value
            if key == "badge_enabled" { updateIcon() }
            if ["quiet", "push_enabled"].contains(key) { await scheduleLocal() }
        }
        let version = pendingCount == 0 && !preferenceRevision.isEmpty ? preferenceRevision : nil
        await submit(.init("preferences/", "PATCH", ["changes": .object([key: value])], revision: version))
    }
    func consent(_ topic: String, granted: Bool) async {
        guard ["campaign", "route"].contains(topic) else { return }
        let rev = prefs["consent_revisions"][topic].text
        let body: NoticeValue = [
            "granted": .flag(granted), "copy_rev": "1", "source": "ios_settings",
            "expected_rev": .string(rev.isEmpty ? "0" : rev),
        ]
        await submit(.init("consents/\(topic)/", "PUT", body))
    }

    nonisolated static func quiet(at date: Date, settings: NoticeValue) -> Bool {
        guard settings["enabled"].bool() else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: settings["zone"].text) ?? .current
        let hhmm = String(
            format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        let start = settings["start"].text
        let end = settings["end"].text
        return start > end ? hhmm >= start || hhmm < end : hhmm >= start && hhmm < end
    }
    func quiet(at date: Date) -> Bool { Self.quiet(at: date, settings: prefs["quiet"]) }

    func reschedule(force: Bool = false) async {
        guard alive, online, force || Date.now.timeIntervalSince(lastRemindersFetch) > 30 else { return }
        guard !reminderLoading else {
            repeatReminders = repeatReminders || force
            return
        }
        reminderLoading = true
        defer {
            reminderLoading = false
            if repeatReminders {
                repeatReminders = false
                Task { await reschedule(force: true) }
            }
        }
        var records: [NoticeValue] = []
        var next = ""
        var seen = Set<String>()
        do {
            repeat {
                let query =
                    next.isEmpty
                    ? "" : "&cursor=" + (next.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
                let response = try await request(.init("reminders/?horizon_days=90" + query))
                records += response["items"].values
                next = response["next_cursor"].text
                guard seen.insert(next).inserted else { return }
            } while !next.isEmpty
            lastRemindersFetch = .now
            reminders = records
            try await db.put("reminders", .list(records))
            await scheduleLocal()
        } catch {}
    }
    func alarm(_ id: String, enabled: Bool) async {
        if enabled { alarms.insert(id) } else { alarms.remove(id) }
        do { try await db.put("alarms", .list(alarms.map(NoticeValue.string))) } catch {
            queueMessage = L10n.ui("本机提醒未保存")
            return
        }
        await scheduleLocal()
    }
    var canScheduleReminders: Bool {
        allowed && prefs["push_enabled"].bool(true) && prefs["topics"]["trip"].bool(true)
    }

    nonisolated static func reminderDate(_ plan: NoticeValue) -> Date? {
        guard plan["state"].text == "confirmed", plan["slots"].values.contains("local_2h"),
            NoticeCard.valid(plan["route_ref"].text), let meet = try? ChatWire.date(plan["meet_at"].text)
        else { return nil }
        return meet.addingTimeInterval(-7200)
    }

    func alarmDescription(_ plan: NoticeValue) -> String {
        guard let at = Self.reminderDate(plan), at > .now else { return L10n.ui("已过提醒时间或安排有变，已跳过本机提醒。") }
        guard canScheduleReminders else { return L10n.ui("本机提醒未开启，请检查系统权限、账号提醒和行程分类开关。") }
        if quiet(at: at) { return L10n.ui("提醒时间在免打扰时段内，本机将跳过此次提醒。") }
        if scheduled.contains(plan["plan_ref"].text) {
            return L10n.ui("仅此设备 · ") + at.formatted(date: .abbreviated, time: .shortened) + L10n.ui(" 提醒")
        }
        if !upcomingReminders().contains(where: { $0.1 == plan["plan_ref"].text }) {
            return L10n.ui("本机优先安排最近 32 个提醒，空出名额后将自动补排。")
        }
        return L10n.ui("尚未排入本机提醒，请稍后重试。")
    }
    func upcomingReminders(now: Date = .now) -> [(String, String, Date, NoticeValue)] {
        let prefix = "hk30." + scope + "."
        var wanted: [(String, String, Date, NoticeValue)] = []
        if canScheduleReminders {
            for plan in reminders {
                let id = plan["plan_ref"].text
                guard alarms.contains(id), let trigger = Self.reminderDate(plan), trigger > now, !quiet(at: trigger)
                else { continue }
                wanted.append(
                    (
                        prefix + id + "." + plan["time_rev"].text + (prefs["sound"].bool(true) ? ".sound" : ".silent"),
                        id, trigger, plan
                    ))
            }
        }
        wanted.sort { $0.2 < $1.2 }
        return Array(wanted.prefix(32))
    }
    func scheduleLocal() async {
        alarmJob?.cancel()
        let previous = alarmJob
        let job = Task {
            await previous?.value
            guard alive, !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("hk30.") }
            guard alive, !Task.isCancelled else { return }
            let selected = upcomingReminders()
            let ids = Set(selected.map(\.0))
            let existing = Set(pending.map(\.identifier))
            center.removePendingNotificationRequests(withIdentifiers: Array(existing.subtracting(ids)))
            var success = Set<String>()
            for (key, planID, at, plan) in selected {
                guard alive, !Task.isCancelled else { return }
                if !existing.contains(key) {
                    let content = UNMutableNotificationContent()
                    content.title = L10n.ui("行程提醒")
                    content.body = L10n.ui("请打开徒步核对最新安排", L10n.appName)
                    content.categoryIdentifier = "HK_OPEN"
                    if prefs["sound"].bool(true) { content.sound = .default }
                    content.userInfo = [
                        "v": 1, "event_ref": ChatDatabase.fingerprint(Data(key.utf8)),
                        "route_ref": plan["route_ref"].text, "binding_rev": scope,
                        "expires_at": Int(at.timeIntervalSince1970) + 7200,
                    ]
                    let calendar = Calendar(identifier: .gregorian)
                    let parts = calendar.dateComponents(in: TimeZone.gmt, from: at)
                    var date = DateComponents()
                    date.timeZone = .gmt
                    date.year = parts.year
                    date.month = parts.month
                    date.day = parts.day
                    date.hour = parts.hour
                    date.minute = parts.minute
                    date.second = parts.second
                    do {
                        try await center.add(
                            .init(
                                identifier: key, content: content,
                                trigger: UNCalendarNotificationTrigger(dateMatching: date, repeats: false)))
                        if !alive {
                            center.removePendingNotificationRequests(withIdentifiers: [key])
                            return
                        }
                    } catch { continue }
                }
                success.insert(planID)
            }
            scheduled = success
        }
        alarmJob = job
        await job.value
    }
}
