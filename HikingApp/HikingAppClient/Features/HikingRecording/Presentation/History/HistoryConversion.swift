import SwiftUI

struct HistoryConversion: View {
    @ObservedObject var session: HikingRecordingSession
    let files: HikingGPXFiles
    let entries: [HikingGPXFiles.Entry]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hikingActivityCloudSync) private var cloud
    @State private var pending = [HikingGPXFiles.Entry]()
    @State private var selected = Set<UUID>()
    @State private var busy = false
    @State private var issues = [String]()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L10n.ui("只选择自己实际走过的线路。补录会保留原线路，按轨迹日期计入徒步，开启自动同步后私密上传。"))
                    if let cloud, cloud.accountID != nil, !cloud.isEnabled {
                        NavigationLink(L10n.ui("自动同步已暂停，前往设置")) { HikingCloudSyncSettings(cloud: cloud) }
                    }
                    if pending.isEmpty { Text(L10n.ui("没有待补录的线路")) }
                    else {
                        Button(selected.count == pending.count ? L10n.ui("取消全选") : L10n.ui("全选")) {
                            selected = selected.count == pending.count ? [] : Set(pending.map(\.id))
                        }
                    }
                }
                ForEach(pending) { item in
                    Button {
                        if !selected.insert(item.id).inserted { selected.remove(item.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            ImportLibraryRow(entry: item)
                        }
                    }
                }
                ForEach(issues.indices, id: \.self) { Text(issues[$0]).foregroundStyle(.secondary) }
            }
            .onAppear { issues = session.historyImportIssues; reload() }
            .navigationTitle(L10n.ui("补录徒步"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("补录 {1} 条", "\(selected.count)")) { busy = true }.disabled(selected.isEmpty)
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .overlay { if busy { ProgressView(L10n.ui("正在补录…")).padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
            .task(id: busy) {
                guard busy else { return }
                issues = await session.addHistory(pending.filter { selected.contains($0.id) }, files: files)
                session.historyImportIssues = issues
                busy = false
                reload()
                if issues.isEmpty { dismiss() }
            }
        }
    }

    private func reload() {
        do {
            pending = try session.store?.remainingImports(entries) ?? []
            selected.formIntersection(pending.map(\.id))
            if entries.count == 1, let item = pending.first { selected = [item.id] }
        } catch { issues = [error.localizedDescription] }
    }
}
