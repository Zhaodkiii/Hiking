import SwiftUI

struct HikingDestinationVisibilityView: View {
    let api: DestinationAPI
    let record: HikingDestination
    let onSaved: (HikingDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var merging = false
    @State private var query = ""
    @State private var options: [HikingDestination] = []
    @State private var target: HikingDestination?
    @State private var reason = ""
    @State private var submitting = false
    @State private var confirm = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker(L10n.ui("操作"), selection: $merging) {
                    Text(L10n.ui("隐藏")).tag(false)
                    Text(L10n.ui("合并")).tag(true)
                }.pickerStyle(.segmented)
                Section(L10n.ui("公开展示的影响")) {
                    Text(L10n.ui("{1} 将退出公开发现。", "\(record.name)"))
                    Text(L10n.ui("当前有 {1} 条公开归属线路。历史引用保留，需公开展示的线路应另行确认归属。", "\(record.publishedRouteCount)"))
                }
                if merging {
                    Section(L10n.ui("合并到")) {
                        TextField(L10n.ui("搜索已公开目的地"), text: $query)
                        if let target { LabeledContent(L10n.ui("已选"), value: target.name) }
                        ForEach(options.filter { $0.id != record.id }) { option in
                            Button(option.name + " · " + option.regionCode) { target = option }
                        }
                    }
                }
                TextField(L10n.ui("填写变更原因"), text: $reason, axis: .vertical)
                if let error { Text(error).foregroundStyle(.red) }
                Button(merging ? L10n.ui("确认合并") : L10n.ui("确认隐藏"), role: .destructive) { confirm = true }
                    .disabled(submitting || (merging && target == nil) || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle(L10n.ui("维护公开状态"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("返回")) { dismiss() }.disabled(submitting) } }
            .confirmationDialog(merging ? L10n.ui("合并目的地？") : L10n.ui("隐藏目的地？"), isPresented: $confirm, titleVisibility: .visible) {
                Button(merging ? L10n.ui("合并") : L10n.ui("隐藏"), role: .destructive) { Task { await submit() } }
            }
            .interactiveDismissDisabled(submitting)
        }
        .task(id: query) {
            guard !query.isEmpty else { options = []; return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let list = try await api.manageDestinations(query: query, status: "published")
                try Task.checkCancellation()
                options = list.items
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func submit() async {
        submitting = true
        defer { submitting = false }
        do {
            onSaved(try await api.changeVisibility(record, mergeInto: merging ? target?.id : nil,
                                                  reason: reason.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch { self.error = error.localizedDescription }
    }
}
