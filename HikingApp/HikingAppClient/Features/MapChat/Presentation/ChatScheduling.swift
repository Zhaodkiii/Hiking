import SwiftUI

struct ChatScheduleView: View {
    let room: ChatRoom
    let draft: Binding<String>
    let create: Bool
    @State private var jobs: [ChatScheduled] = []
    @State private var next: String?
    @State private var cached = false
    @State private var editing: ChatScheduled?
    @State private var bodyText = ""
    @State private var original = ""
    @State private var sendAt = Date().addingTimeInterval(3600)
    @State private var working = false
    @Environment(\.appFeedback) private var feedback
    @State private var creating = false
    @State private var key = UUID().uuidString
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    private var trimmed: String { bodyText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        room.canScheduleText && !trimmed.isEmpty && trimmed.count <= 500 && trimmed.utf8.count <= 8192 &&
        trimmed.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).count <= 8 &&
        (60...2_592_000).contains(sendAt.timeIntervalSinceNow)
    }
    var body: some View {
        Form {
            if creating || editing != nil {
                Section(L10n.ui("发送到") + room.title) {
                    TextEditor(text: $bodyText).frame(minHeight: 96)
                    DatePicker(L10n.ui("发送时间"), selection: $sendAt, in: Date()...Date().addingTimeInterval(2_592_000))
                    Text(TimeZone.current.identifier + L10n.ui(" · 1 分钟后至 30 天内")).font(.caption).foregroundStyle(.secondary)
                }
                Button(editing == nil ? L10n.ui("确认定时发送") : L10n.ui("保存修改")) {
                    run {
                        let command = ScheduleWrite(body: trimmed, sendAt: sendAt.ISO8601Format(),
                            timeZone: editing == nil ? TimeZone.current.identifier : nil, expectedVersion: editing?.version)
                        if let editing {
                            let _: ChatScheduled = try await runtime.api.patch("me/scheduled/\(editing.id)/", body: command, key: key)
                        } else {
                            let _: ChatScheduled = try await runtime.api.post("rooms/\(room.id)/scheduled/", body: command, key: key)
                            if draft.wrappedValue == original { draft.wrappedValue = "" }
                        }
                        creating = false; editing = nil
                        if create { dismiss() } else { try await reload() }
                    }
                }.disabled(!valid)
                Button(L10n.ui("返回列表")) { creating = false; editing = nil; run { try await reload() } }
            } else {
                Button(L10n.ui("新建定时消息"), systemImage: "plus") { start() }.disabled(!room.canScheduleText)
                if cached { Label(L10n.ui("本地记录 · 联网后确认发送状态"), systemImage: "clock") }
                ForEach(jobs) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(job.body)
                        Text(ChatDate.display(job.sendAt) + " · " + status(job.state)).font(.caption).foregroundStyle(.secondary)
                        if !cached && ["waiting", "scheduled", "pending"].contains(job.state) {
                            Menu(L10n.ui("管理")) {
                                Button(L10n.ui("修改")) { start(job) }
                                Button(L10n.ui("立即发送")) { change(job, cancel: false) }
                                Button(L10n.ui("取消定时"), role: .destructive) { change(job, cancel: true) }
                            }
                        }
                    }
                }
                if let next { Button(L10n.ui("加载更多")) { run { try await reload(cursor: next) } } }
            }
        }.disabled(working)
        .task {
            if create { start() } else {
                jobs = (try? await runtime.store().cachedSchedules(in: room)) ?? []
                cached = !jobs.isEmpty
                run { try await reload() }
            }
        }
        .onChange(of: runtime.personalRevision) {
            if !working && !creating && editing == nil { run { try await reload() } }
        }
        .refreshable { if !working && !creating && editing == nil { run { try await reload() } } }
        .onChange(of: bodyText) { key = UUID().uuidString }
        .onChange(of: sendAt) { key = UUID().uuidString }
    }

    private func start(_ job: ChatScheduled? = nil) {
        key = UUID().uuidString
        editing = job
        creating = job == nil
        original = draft.wrappedValue
        bodyText = job?.body ?? original
        sendAt = ChatDate.parse(job?.sendAt) ?? Date().addingTimeInterval(3600)
    }

    private func reload(cursor: String? = nil) async throws {
        let db = try await runtime.store()
        let checkpoint = try await db.privateCursor()
        let epoch = runtime.generation
        let page: ChatResultPage<ChatScheduled> = try await runtime.api.get("me/scheduled/", query: ["room_id":room.id, "limit":"50", "cursor":cursor])
        guard runtime.generation == epoch, runtime.activeRoom?.id == room.id else { throw ChatFailure.stale }
        try await db.storeSchedules(page.items, in: room, after: checkpoint, replace: cursor == nil)
        if cursor == nil { jobs = [] }
        jobs += page.items.filter { item in !jobs.contains(where: { $0.id == item.id }) }
        cached = false
        next = page.next
    }

    private func change(_ job: ChatScheduled, cancel: Bool) {
        run {
            let path = "me/scheduled/\(job.id)/"
            if cancel {
                let _: ChatScheduled = try await runtime.api.delete(path, query: ["expected_version":String(job.version)])
            } else {
                let _: ChatScheduled = try await runtime.api.post(path + "send/", body: ["expected_version":job.version])
            }
            try await reload()
        }
    }

    private func status(_ state: String) -> String {
        ["waiting":L10n.ui("等待发送"),"scheduled":L10n.ui("等待发送"),"pending":L10n.ui("等待发送"),"sending":L10n.ui("发送中"),"published":L10n.ui("已发送"),
         "sent":L10n.ui("已发送"),"cancelled":L10n.ui("已取消"),"failed":L10n.ui("发送失败"),"expired":L10n.ui("已过期")][state] ?? L10n.ui("状态已更新")
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { try await operation() } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.schedule") } }
        }
    }
}

private struct ScheduleWrite: Encodable {
    let body: String
    let sendAt: String
    let timeZone: String?
    let expectedVersion: Int?
}
