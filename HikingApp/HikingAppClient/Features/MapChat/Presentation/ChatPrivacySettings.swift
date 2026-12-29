import SwiftUI

struct ChatPrivacySettings: View {
    @Environment(ChatRuntime.self) private var runtime
    @State private var prefs: ChatPrefs?
    @State private var blocks = ChatPages<ChatRelation>()
    @State private var denies = ChatPages<ChatRelation>()
    @State private var cases = ChatPages<ChatCase>()
    @Environment(\.appFeedback) private var feedback
    @State private var cleanup: ChatCleanup?
    @State private var preview: ChatCleanupPreview?
    @State private var appeal: ChatCase?
    @State private var reason = ""
    @State private var saving = false
    @State private var removal: ChatRelation?
    @State private var removalPath = ""

    var body: some View {
        Form {
            Section(L10n.ui("联系权限")) {
                if let prefs {
                    Toggle(L10n.ui("允许陌生人私聊"), isOn: flag(prefs, \.allowStrangerDm))
                }
                Button(L10n.ui("清除历史消息中的位置"), role: .destructive) {
                    Task {
                        do { preview = try await runtime.api.get("me/location-cleanups/preview/") }
                        catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.privacy") } }
                    }
                }
                if let cleanup {
                    Text(cleanup.completedAt == nil ? L10n.ui("正在清除，已处理 {1} 条", "\(cleanup.affectedCount)") :
                            L10n.ui("已清除 {1} 条位置", "\(cleanup.affectedCount)"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.disabled(saving)
            relations(L10n.ui("已屏蔽"), blocks, "me/blocks/")
            relations(L10n.ui("黑名单"), denies, "me/denies/")
            Section(L10n.ui("举报与申诉记录")) {
                if !cases.loading && cases.errorMessage == nil && cases.items.isEmpty {
                    Text(L10n.ui("暂无举报与申诉记录")).foregroundStyle(.secondary)
                }
                ForEach(cases.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ChatDate.display(item.createdAt)).font(.caption).foregroundStyle(.secondary)
                        Text(item.conclusion ?? (item.state == "resolved" ? L10n.ui("已处理") : L10n.ui("处理中")))
                        if item.state == "resolved" {
                            Button(L10n.ui("申诉")) { reason = ""; appeal = item }
                        }
                    }
                }
                ChatPageFooter(pages: cases) { await cases.load(runtime.api, "me/cases/", more: $0) }
            }
        }
        .navigationTitle(L10n.ui("隐私与举报"))
        .settingsSurface()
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
                    if !Task.isCancelled { feedback.warning(L10n.ui("清除进度暂时不可用。"), source: "chat.privacy") }
                    return
                }
            }
        }
        .task { await load() }.refreshable { await load() }
        .confirmationDialog(L10n.ui("将清除 {1} 条消息的位置信息，操作不可撤销", "\(preview?.count ?? 0)"),
                            isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } }),
                            titleVisibility: .visible, presenting: preview) { item in
            Button(L10n.ui("确认清除"), role: .destructive) {
                Task {
                    do {
                        let job: ChatCleanup = try await runtime.api.post("me/location-cleanups/",
                            body: ChatStartCleanupBody(confirmationToken: item.confirmationToken,
                                                       clientRequestId: UUID().uuidString))
                        cleanup = job
                        feedback.success(job.completedAt == nil ? L10n.ui("已提交清除申请") : L10n.ui("已清除 {1} 条位置", "\(job.affectedCount)"), source: "chat.privacy")
                    } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.privacy") } }
                }
            }
        }
        .alert(L10n.ui("申诉理由"), isPresented: Binding(get: { appeal != nil }, set: { if !$0 { appeal = nil } }),
               presenting: appeal) { item in
            TextField(L10n.ui("请输入理由"), text: $reason)
            Button(L10n.ui("取消"), role: .cancel) {}
            Button(L10n.ui("提交")) {
                Task {
                    do {
                        let _: ChatCase = try await runtime.api.post("me/appeals/",
                            body: ChatAppealBody(caseId: item.id, reason: reason))
                        await cases.load(runtime.api, "me/cases/")
                    } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.privacy") } }
                }
            }.disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(removalPath == "me/blocks/" ? L10n.ui("解除屏蔽？") : L10n.ui("从黑名单移除？"),
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            titleVisibility: .visible, presenting: removal) { item in
            Button(L10n.ui("确认解除"), role: .destructive) {
                let path = removalPath
                Task {
                    do {
                        let _: ChatAck = try await runtime.api.delete(path + item.id + "/")
                        let list = path == "me/blocks/" ? blocks : denies
                        await list.load(runtime.api, path)
                        try await runtime.refreshThreads()
                    } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.privacy") } }
                }
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: { item in
            Text(removalPath == "me/blocks/" ? L10n.ui("将重新显示「{1}」的可见消息。", "\(item.name)") : L10n.ui("「{1}」可按当前隐私设置与你联系。", "\(item.name)"))
        }
    }

    private func load() async {
        do { prefs = try await runtime.api.get("me/contact-settings/") }
        catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.privacy") } }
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
                } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.privacy") }; await load() }
            }
        })
    }

    private func relations(_ title: String, _ pages: ChatPages<ChatRelation>, _ path: String) -> some View {
        Section(title) {
            if !pages.loading && pages.errorMessage == nil && pages.items.isEmpty {
                Text(path == "me/denies/" ? L10n.ui("黑名单为空") : L10n.ui("暂无已屏蔽的用户")).foregroundStyle(.secondary)
            }
            ForEach(pages.items) { item in
                HStack {
                    Text(item.name)
                    Spacer()
                    Button(L10n.ui("解除")) {
                        removalPath = path
                        removal = item
                    }.buttonStyle(.bordered)
                }
            }
            ChatPageFooter(pages: pages) { await pages.load(runtime.api, path, more: $0) }
        }
    }
}
