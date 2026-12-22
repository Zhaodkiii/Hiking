import SwiftUI

struct NoticeSettingsView: View {
    var signIn: (() -> Void)?
    @State private var prompt = false
    @State private var guestStatus = "unknown"
    @State private var manualPath = false
    @Environment(\.openURL) private var openURL
    var body: some View {
        Group {
            if let service = NoticeHub.shared.current {
                Form {
                    NoticeStatus(service: service)
                    if let changes = service.preferenceConflict {
                        NoticePreferenceConflict(service: service, changes: changes)
                    }
                    Section {
                        LabeledContent("系统通知", value: Self.permissionTitle(service.permission))
                        if service.permission == "denied" {
                            Label("系统通知已关闭，仍可在消息页查看。", systemImage: "exclamationmark.circle")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if service.allowed {
                            if service.permission != "authorized" {
                                Text("通知可能安静显示，横幅与声音由 iOS 决定。").font(.footnote)
                            }
                            if ["alert", "sound", "badge"].contains(where: {
                                service.capabilities[$0].text != "enabled"
                            }) {
                                NoticeCapabilityRows(service: service)
                                Text("部分项目已关闭或受限。前往系统设置可调整本机展示，不影响账号偏好。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            NoticeRegistrationStatus(service: service)
                        }
                        if service.permission == "notDetermined" {
                            Button("开启通知") { prompt = true }
                        } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            Button("前往系统设置") { openURL(url) { opened in manualPath = !opened } }
                            if manualPath { Text("请前往 iOS 设置 → 通知 → 徒步") }
                        }
                        if service.allowed {
                            NoticeSwitch(service: service, key: "badge_enabled", title: "桌面角标")
                        }
                        NavigationLink("设备与推送自检") { NoticeDiagnostics(service: service) }
                    } header: {
                        Text("本机")
                    } footer: {
                        Text("系统通知关闭后，仍可在消息页查看通知。桌面角标只统计主列表未静音的消息。")
                    }
                    Section {
                        NoticeSwitch(service: service, key: "push_enabled", title: "接收推送通知")
                        NavigationLink("分类提醒") { NoticeTopics(service: service) }
                        NavigationLink("免打扰时段") { QuietHours(service: service) }
                            .badge(service.prefs["quiet"]["enabled"].bool() ? "开启" : "关闭")
                        NoticeSwitch(service: service, key: "sound", title: "允许通知声音")
                    } header: {
                        Text("账号提醒")
                    } footer: {
                        Text("声音最终由 iOS 决定。单个会话可在聊天详情中单独设置。")
                    }
                    Section("应用内提醒") {
                        NoticeSwitch(service: service, key: "in_app_banner", title: "横幅")
                        NoticeSwitch(service: service, key: "in_app_sound", title: "声音", initial: false)
                        NoticeSwitch(service: service, key: "in_app_haptic", title: "触感", initial: false)
                    }
                    NoticePrivacyOptions(service: service)
                    NavigationLink("查看通知中心") { NoticeCenterView() }
                }
                .task {
                    await service.inspectPermission()
                    await service.refreshPreferences()
                }
                .noticeGuide(isPresented: $prompt)
            } else {
                Form {
                    Section("本机") {
                        LabeledContent("系统通知", value: Self.permissionTitle(guestStatus))
                    }
                    Section {
                        if let signIn { Button("登录", action: signIn) }
                    } header: {
                        Text("账号提醒需登录")
                    } footer: {
                        Text("未登录时不会订阅账号消息。")
                    }
                }.task { guestStatus = await NoticePermissions.live.read().0 }
            }
        }
        .navigationTitle("消息通知")
        .navigationBarTitleDisplayMode(.inline)
    }
    static func permissionTitle(_ permission: String) -> String {
        switch permission {
        case "notDetermined": "未询问"
        case "denied": "已关闭"
        case "authorized": "已开启"
        case "provisional", "ephemeral": "临时或安静授权"
        default: "正在检查"
        }
    }
}

struct NoticePrivacyOptions: View {
    let service: NoticeSession
    var body: some View {
        Section {
            Picker(
                "锁屏预览",
                selection: Binding(
                    get: { service.prefs["preview"].text == "type" ? "type" : "generic" },
                    set: { value in Task { await service.change("preview", .string(value)) } })
            ) {
                Text("通用提醒").tag("generic")
                Text("显示类型").tag("type")
            }
            NoticeSwitch(service: service, key: "in_app_detail", title: "应用内显示类型", initial: false)
        } header: {
            Text("隐私")
        } footer: {
            Text(service.prefs["preview"].text == "type" ? "示例　行程有更新，请打开查看" : "示例　徒步有新消息")
        }
        Section {
            consent(service, "campaign", "活动通知")
            consent(service, "route", "路线推荐")
        } header: {
            Text("自选订阅")
        } footer: {
            Text("开启即同意接收对应推荐，按本地时间 09:00–20:00 发送。每天最多 1 条，7 天最多 2 条。可随时关闭。离线变更将在联网确认后生效。")
        }

    }
    private func consent(_ service: NoticeSession, _ key: String, _ title: String) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { service.prefs["consent_topics"].values.contains(.string(key)) },
                set: { v in Task { await service.consent(key, granted: v) } })
        )
        .disabled(service.preferenceRevision.isEmpty && service.online)
    }
}

private struct NoticeSwitch: View {
    let service: NoticeSession
    let key: String
    let title: String
    var initial = true
    var topic = false
    var body: some View {
        Toggle(
            title,
            isOn: Binding(
                get: {
                    let source = topic ? service.prefs["topics"] : service.prefs
                    return source[key].bool(initial)
                },
                set: { value in
                    Task {
                        if topic {
                            await service.change("topics", .object([key: .flag(value)]))
                        } else {
                            await service.change(key, .flag(value))
                        }
                    }
                })
        )
        .accessibilityIdentifier("notice.toggle." + key)
    }
}

struct NoticeTopics: View {
    let service: NoticeSession
    var body: some View {
        Form {
            Section {
                NoticeSwitch(service: service, key: "chat", title: "私聊", topic: true)
                NoticeSwitch(service: service, key: "team", title: "队伍群", topic: true)
                NoticeSwitch(service: service, key: "requests", title: "陌生人消息", initial: false, topic: true)
                NoticeSwitch(service: service, key: "place", title: "已订阅地点群", initial: false, topic: true)
                NoticeSwitch(service: service, key: "trip", title: "行程与同行", topic: true)
                NoticeSwitch(service: service, key: "social", title: "社交互动", initial: false, topic: true)
                NoticeSwitch(service: service, key: "system", title: "服务公告", initial: false, topic: true)
            } footer: {
                Text(service.prefs["push_enabled"].bool(true) ? "群聊静音不影响行程变更和集合提醒。" : "账号推送已关闭，分类选择将保留，重新开启后生效。")
            }
            NoticeStatus(service: service)
        }.navigationTitle("分类提醒")
    }
}

struct QuietHours: View {
    let service: NoticeSession
    @Environment(\.dismiss) private var dismiss
    @State private var on = false
    @State private var start = Date()
    @State private var end = Date()
    @State private var zone = TimeZone.current.identifier
    private func clock(_ date: Date) -> String {
        let calendar = Calendar.current
        return String(
            format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
    private var quietSummary: String {
        let day = clock(start) > clock(end) ? "次日" : "当日"
        var lines = ["从 \(clock(start)) 至\(day) \(clock(end)) 仅保留站内记录，不补发提醒。"]
        if on, let nextEnd { lines.append("下次恢复提醒 · \(nextEnd)（\(zone)）") }
        if zone != TimeZone.current.identifier { lines.append("当前设备时区不同，将按所选时区计算。") }
        return lines.joined(separator: "\n")
    }

    private var nextEnd: String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .current
        let components = Calendar.current.dateComponents([.hour, .minute], from: end)
        guard let next = calendar.nextDate(after: .now, matching: components, matchingPolicy: .nextTime) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: next)
    }
    private func date(_ key: String, hour: Int) -> Date {
        let parts = service.prefs["quiet"][key].text.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: parts.first ?? hour, minute: parts.last ?? 0, second: 0, of: Date())
            ?? Date()
    }
    var body: some View {
        Form {
            Toggle("开启免打扰", isOn: $on)
            Section {
                DatePicker("开始", selection: $start, displayedComponents: .hourAndMinute)
                DatePicker("结束", selection: $end, displayedComponents: .hourAndMinute)
                Picker("时区", selection: $zone) {
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
                }
            } footer: {
                if clock(start) == clock(end) {
                    Text("开始与结束时间不能相同").foregroundStyle(.red)
                } else {
                    Text(quietSummary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("免打扰时段")
        .onAppear {
            start = date("start", hour: 22)
            end = date("end", hour: 8)
            on = service.prefs["quiet"]["enabled"].bool()
            if !service.prefs["quiet"]["zone"].text.isEmpty { zone = service.prefs["quiet"]["zone"].text }
        }
        .toolbar {
            Button("保存") {
                let settings: NoticeValue = [
                    "enabled": .flag(on), "start": .string(clock(start)), "end": .string(clock(end)),
                    "zone": .string(zone),
                ]
                Task {
                    await service.change("quiet", settings)
                    dismiss()
                }
            }.disabled(clock(start) == clock(end))
        }
    }
}

struct NoticeDiagnostics: View {
    let service: NoticeSession
    @State private var selected: NoticeValue?
    static func reason(_ code: String) -> String? {
        switch code {
        case "channel_disabled": "服务端暂未开启推送，站内消息不受影响。"
        case "account_disabled": "账号提醒已关闭，可在消息通知中重新开启。"
        case "permission": "系统通知已关闭，请前往系统设置检查。"
        case "permission_pending": "尚未授权，开启后可接收系统提醒。"
        case "unregistered": "本机尚未完成登记，请联网重试。"
        case "disabled": "此设备已停用推送，可在下方重新开启。"
        case "expired": "本次登记已过期，请重新连接。"
        default: nil
        }
    }
    var body: some View {
        Form {
            Section("本机") {
                LabeledContent("登记状态", value: service.endpointState)
                LabeledContent("账号连接", value: service.online ? "在线" : "离线")
                LabeledContent("系统通知", value: NoticeSettingsView.permissionTitle(service.permission))
                LabeledContent("接收环境", value: NoticeHub.environment)
                ForEach(["alert", "sound", "badge", "lock_screen", "notification_center"], id: \.self) { key in
                    let names = [
                        "alert": "横幅", "sound": "声音", "badge": "角标", "lock_screen": "锁定屏幕",
                        "notification_center": "通知中心",
                    ]
                    LabeledContent(
                        names[key] ?? key, value: service.capabilities[key].text == "enabled" ? "已开启" : "未开启")
                }
                if service.diagnostics != .null {
                    if service.diagnostics["binding_ready"] != .null {
                        LabeledContent("服务端设备绑定", value: service.diagnostics["binding_ready"].bool() ? "已绑定" : "未绑定")
                    }
                    LabeledContent("推送通道", value: service.diagnostics["readiness"].bool() ? "已就绪" : "未就绪")
                    if let reason = Self.reason(service.diagnostics["reason"].text) {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let last = try? ChatWire.date(service.diagnostics["last_seen"].text) {
                        LabeledContent("最近登记", value: last.formatted())
                    }
                }
                Button("刷新状态") {
                    Task {
                        await service.checkDevice()
                        await service.fetchDevices()
                    }
                }
                Button("重新开启本机提醒") { Task { await service.ask() } }
            }
            Section {
                ForEach(service.devices, id: \.fields) { device in
                    HStack {
                        Text(device["alias"].text)
                        Spacer()
                        if device["is_current"].bool() {
                            Text("本机").foregroundStyle(.secondary)
                        } else if device["enabled"].bool() {
                            Button("停止推送", role: .destructive) { selected = device }
                        } else {
                            Text("已停止").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("已登录设备")
            } footer: {
                Text("停止推送不会退出其他设备上的账号。")
            }
            NoticeStatus(service: service)
        }
        .navigationTitle("设备与推送自检")
        .task {
            await service.checkDevice()
            await service.fetchDevices()
        }
        .confirmationDialog(
            "停止向此设备发送通知？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
            titleVisibility: .visible, presenting: selected
        ) { device in
            Button("停止推送", role: .destructive) { Task { await service.disableDevice(device) } }
        }
    }
}

struct NoticeRoomPolicy: View {
    let room: ChatRoom
    @Environment(ChatRuntime.self) private var runtime
    @State private var mode = "inherit"
    @State private var revision = ""
    @State private var epoch = ""
    @State private var problem = false
    @State private var saving = false
    var body: some View {
        Form {
            if let service = NoticeHub.shared.current {
                Section {
                    Picker(
                        "提醒方式",
                        selection: Binding(
                            get: { mode },
                            set: { next in
                                Task {
                                    saving = true
                                    defer { saving = false }
                                    do {
                                        let result = try await service.request(
                                            .init(
                                                "rooms/\(room.id)/policy/", "PUT",
                                                [
                                                    "mode": .string(next), "expected_rev": .string(revision),
                                                    "membership_epoch": .string(epoch),
                                                ]))
                                        mode = result["mode"].text
                                        revision = result["revision"].text
                                        try await runtime.refreshThreads()
                                        await service.syncBadge()
                                    } catch { problem = true }
                                }
                            })
                    ) {
                        Text("跟随默认").tag("inherit")
                        Text("全部消息").tag("all")
                        if room.type != "direct" { Text("仅提到我").tag("mentions") }
                        Text("免打扰").tag("mute")
                    }.pickerStyle(.inline).disabled(saving || revision.isEmpty)
                } footer: {
                    Text("仍需开启对应类型的提醒。群聊免打扰不影响行程变更。")
                }
                if problem { Button("加载失败，重新检查") { Task { await load(service) } } }
            }
        }
        .navigationTitle("会话提醒")
        .task { if let service = NoticeHub.shared.current { await load(service) } }
    }
    private func load(_ service: NoticeSession) async {
        do {
            let result = try await service.request(.init("preferences/?scope=room&scope_id=\(room.id)"))
            epoch = result["membership_epoch"].text
            mode = result["values"]["mode"].text
            revision = result["revision"].text
            problem = false
        } catch { problem = true }
    }
}

struct PlanAlarmOption: View {
    let id: String
    @State private var ask = false
    var body: some View {
        if let service = NoticeHub.shared.current,
            let plan = service.reminders.first(where: { $0["plan_ref"].text == id })
        {
            Toggle(
                "集合前 2 小时提醒",
                isOn: Binding(
                    get: { service.alarms.contains(id) },
                    set: { on in
                        if on && !service.allowed { ask = true } else { Task { await service.alarm(id, enabled: on) } }
                    })
            )
            .confirmationDialog("允许通知后，这台设备可以在集合前提醒你。", isPresented: $ask, titleVisibility: .visible) {
                Button("继续") {
                    Task {
                        await service.ask()
                        if service.allowed { await service.alarm(id, enabled: true) }
                    }
                }
                Button("暂不开启", role: .cancel) {}
            }
            Text(service.alarms.contains(id) ? service.alarmDescription(plan) : "仅在此设备提醒，不影响其他设备。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct NoticeCapabilityRows: View {
    let service: NoticeSession
    var body: some View {
        ForEach(["alert", "sound", "badge"], id: \.self) { key in
            let names = ["alert": "横幅", "sound": "声音", "badge": "标记"]
            let status = service.capabilities[key].text
            LabeledContent(names[key] ?? key, value: status == "enabled" ? "已开启" : status == "disabled" ? "已关闭" : "不可用")
        }
    }
}

struct NoticeRegistrationStatus: View {
    let service: NoticeSession
    var body: some View {
        if ["正在登记设备", "等待设备令牌", "等待登记"].contains(service.endpointState) {
            HStack {
                ProgressView()
                Text("正在连接通知服务")
            }
        } else if service.endpointState == "已连接" {
            LabeledContent("推送服务", value: service.endpointState)
        } else {
            ContentUnavailableView {
                Label(service.endpointState, systemImage: "bell.slash")
            } description: {
                if service.registeredAt != .distantPast {
                    Text("最近登记 · " + service.registeredAt.formatted())
                }
            } actions: {
                Button("重新连接") { Task { await service.ask() } }
                    .disabled(!service.online)
            }
        }
    }
}

struct NoticePermissionGuide: View {
    let proceed: () -> Void
    let postpone: () -> Void
    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    private var content: some View {
        VStack(spacing: 14) {
            Image(systemName: "bell.badge").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
            Text("及时收到行程变更").font(.title2.bold())
            Text("开启通知后，可及时收到集合安排、审批结果和新消息。即使不开启，仍可在消息页查看。")
                .foregroundStyle(.secondary)
            Button(action: proceed) { Text("继续").frame(maxWidth: .infinity, minHeight: 34) }
                .buttonStyle(.borderedProminent)
            Button("暂不开启", action: postpone).frame(minHeight: 44)
        }.multilineTextAlignment(.center).padding(24)
    }
}

private struct NoticePermissionSheet: ViewModifier {
    @Binding var isPresented: Bool
    @State private var requestFor: NoticeSession?
    func body(content: Content) -> some View {
        content.sheet(
            isPresented: $isPresented,
            onDismiss: {
                guard let session = requestFor else { return }
                requestFor = nil
                guard session === NoticeHub.shared.current else { return }
                Task { await session.ask() }
            }
        ) {
            NoticePermissionGuide(
                proceed: {
                    requestFor = NoticeHub.shared.current
                    isPresented = false
                }, postpone: { isPresented = false }
            )
            .onAppear {
                if let service = NoticeHub.shared.current {
                    UserDefaults.standard.set(true, forKey: "notice.prompted." + service.scope)
                }
            }
        }
    }
}

extension View {
    func noticeGuide(isPresented: Binding<Bool>) -> some View {
        modifier(NoticePermissionSheet(isPresented: isPresented))
    }
}

struct NoticePreferenceConflict: View {
    let service: NoticeSession
    let changes: NoticeValue
    private func label(_ key: String) -> String {
        [
            "push_enabled": "账号推送", "badge_enabled": "桌面角标", "sound": "通知声音", "preview": "锁屏预览",
            "in_app_detail": "应用内显示类型", "in_app_sound": "应用内声音", "in_app_haptic": "应用内触感",
            "in_app_banner": "应用内横幅", "quiet": "免打扰时段", "chat": "私聊", "team": "队伍群", "requests": "陌生人消息",
            "place": "地点群", "trip": "行程", "system": "服务公告", "social": "社交互动",
        ][key] ?? "提醒"
    }
    private func describe(_ value: NoticeValue) -> String {
        if value == "type" { return "显示类型" }
        if value == "generic" { return "通用提醒" }
        if value["enabled"] != .null {
            return value["enabled"].bool()
                ? value["start"].text + " – " + value["end"].text + " · " + value["zone"].text : "关闭"
        }
        return value.bool() ? "开启" : "关闭"
    }
    var body: some View {
        ForEach(changes.fields.keys.sorted(), id: \.self) { key in
            let local = changes[key]
            let field = key == "topics" ? local.fields.keys.sorted().first ?? key : key
            Section(label(field) + " · 设置冲突") {
                LabeledContent("其他设备", value: describe(key == field ? service.prefs[key] : service.prefs[key][field]))
                LabeledContent("本次选择", value: describe(key == field ? local : local[field]))
                Button("保存本次选择") {
                    service.preferenceConflict = nil
                    service.queueMessage = nil
                    Task { await service.change(key, local) }
                }
                Button("保留云端设置") {
                    service.preferenceConflict = nil
                    service.queueMessage = nil
                }
            }
        }
    }
}
