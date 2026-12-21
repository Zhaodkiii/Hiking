import SwiftUI

struct ChatPrivacySettings: View {
    @Environment(ChatRuntime.self) private var runtime
    @State private var prefs: ChatPrefs?
    @State private var blocks = ChatPages<ChatRelation>()
    @State private var denies = ChatPages<ChatRelation>()
    @State private var cases = ChatPages<ChatCase>()
    @State private var notice: String?
    @State private var cleanup: ChatCleanup?
    @State private var preview: ChatCleanupPreview?
    @State private var appeal: ChatCase?
    @State private var reason = ""
    @State private var saving = false
    @State private var removal: ChatRelation?
    @State private var removalPath = ""

    var body: some View {
        Form {
            Section("联系权限") {
                if let prefs {
                    Toggle("允许陌生人私聊", isOn: flag(prefs, \.allowStrangerDm))
                }
                Button("清除历史消息中的位置", role: .destructive) {
                    Task {
                        do { preview = try await runtime.api.get("me/location-cleanups/preview/") }
                        catch { notice = error.localizedDescription }
                    }
                }
                if let cleanup {
                    Text(cleanup.completedAt == nil ? "正在清除，已处理 \(cleanup.affectedCount) 条" :
                            "已清除 \(cleanup.affectedCount) 条位置")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.disabled(saving)
            relations("已屏蔽", blocks, "me/blocks/")
            relations("黑名单", denies, "me/denies/")
            Section("举报与申诉记录") {
                if !cases.loading && cases.errorMessage == nil && cases.items.isEmpty {
                    Text("暂无举报与申诉记录").foregroundStyle(.secondary)
                }
                ForEach(cases.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ChatDate.display(item.createdAt)).font(.caption).foregroundStyle(.secondary)
                        Text(item.conclusion ?? (item.state == "resolved" ? "已处理" : "处理中"))
                        if item.state == "resolved" {
                            Button("申诉") { reason = ""; appeal = item }
                        }
                    }
                }
                ChatPageFooter(pages: cases) { await cases.load(runtime.api, "me/cases/", more: $0) }
            }
        }
        .navigationTitle("隐私与举报")
        .task(id: cleanup?.jobId) {
            guard let id = cleanup?.jobId else { return }
            while !Task.isCancelled, cleanup?.state == "pending" {
                do {
                    try await Task.sleep(for: .seconds(4))
                    let latest: ChatCleanup = try await runtime.api.get("me/location-cleanups/\(id)/")
                    guard !Task.isCancelled, cleanup?.jobId == id else { return }
                    cleanup = latest
                    if latest.completedAt != nil { runtime.invalidateArchive() }
                } catch {
                    if !Task.isCancelled { notice = "清除进度暂时不可用。" }
                    return
                }
            }
        }
        .task { await load() }.refreshable { await load() }
        .confirmationDialog("将清除 \(preview?.count ?? 0) 条消息的位置信息，操作不可撤销",
                            isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } }),
                            titleVisibility: .visible, presenting: preview) { item in
            Button("确认清除", role: .destructive) {
                Task {
                    do {
                        let job: ChatCleanup = try await runtime.api.post("me/location-cleanups/",
                            body: ChatStartCleanupBody(confirmationToken: item.confirmationToken,
                                                       clientRequestId: UUID().uuidString))
                        cleanup = job
                        notice = job.completedAt == nil ? "已提交清除申请" : "已清除 \(job.affectedCount) 条位置"
                    } catch { notice = error.localizedDescription }
                }
            }
        }
        .alert("申诉理由", isPresented: Binding(get: { appeal != nil }, set: { if !$0 { appeal = nil } }),
               presenting: appeal) { item in
            TextField("请输入理由", text: $reason)
            Button("取消", role: .cancel) {}
            Button("提交") {
                Task {
                    do {
                        let _: ChatCase = try await runtime.api.post("me/appeals/",
                            body: ChatAppealBody(caseId: item.id, reason: reason))
                        await cases.load(runtime.api, "me/cases/")
                    } catch { notice = error.localizedDescription }
                }
            }.disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(removalPath == "me/blocks/" ? "解除屏蔽？" : "从黑名单移除？",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            titleVisibility: .visible, presenting: removal) { item in
            Button("确认解除", role: .destructive) {
                let path = removalPath
                Task {
                    do {
                        let _: ChatAck = try await runtime.api.delete(path + item.id + "/")
                        let list = path == "me/blocks/" ? blocks : denies
                        await list.load(runtime.api, path)
                        try await runtime.refreshThreads()
                    } catch { notice = error.localizedDescription }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(removalPath == "me/blocks/" ? "将重新显示「\(item.name)」的可见消息。" : "「\(item.name)」可按当前隐私设置与你联系。")
        }
        .chatNotice($notice)
    }

    private func load() async {
        do { prefs = try await runtime.api.get("me/contact-settings/") }
        catch { if !Task.isCancelled { notice = error.localizedDescription } }
        await blocks.load(runtime.api, "me/blocks/")
        await denies.load(runtime.api, "me/denies/")
        await cases.load(runtime.api, "me/cases/")
    }

    private func flag(_ current: ChatPrefs, _ key: WritableKeyPath<ChatPrefs, Bool>) -> Binding<Bool> {
        Binding(get: { current[keyPath: key] }, set: { value in
            var changed = current
            changed[keyPath: key] = value
            saving = true
            Task {
                defer { saving = false }
                do {
                    prefs = try await runtime.api.patch("me/contact-settings/",
                        body: ChatUpdatePrefsBody(allowStrangerDm: changed.allowStrangerDm,
                                                  expectedRevision: current.revision))
                } catch { notice = error.localizedDescription; await load() }
            }
        })
    }

    private func relations(_ title: String, _ pages: ChatPages<ChatRelation>, _ path: String) -> some View {
        Section(title) {
            if !pages.loading && pages.errorMessage == nil && pages.items.isEmpty {
                Text(title == "黑名单" ? "黑名单为空" : "暂无已屏蔽的用户").foregroundStyle(.secondary)
            }
            ForEach(pages.items) { item in
                HStack {
                    Text(item.name)
                    Spacer()
                    Button("解除") {
                        removalPath = path
                        removal = item
                    }.buttonStyle(.bordered)
                }
            }
            ChatPageFooter(pages: pages) { await pages.load(runtime.api, path, more: $0) }
        }
    }
}
