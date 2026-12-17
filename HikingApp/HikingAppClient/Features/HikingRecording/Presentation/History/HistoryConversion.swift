import SwiftUI

struct HistoryPurposePicker: View {
    @Binding var history: Bool
    @Environment(\.hikingActivityCloudSync) private var cloud

    var body: some View {
        VStack(spacing: 6) {
            Picker("导入为", selection: $history) {
                Text("历史徒步记录").tag(true)
                Text("参考线路").tag(false)
            }.pickerStyle(.segmented)
            Text(history ? (cloud?.isEnabled == true ? "按轨迹时间计入徒步，私密同步到当前账号。" : "按轨迹时间计入徒步，开启自动同步后私密上传。")
                         : "仅保存到我的线路，不计入徒步。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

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
                    Text("只选择自己实际走过的线路。补录会保留原线路，按轨迹日期计入徒步，开启自动同步后私密上传。")
                    if let cloud, cloud.accountID != nil, !cloud.isEnabled {
                        NavigationLink("自动同步已暂停，前往设置") { HikingCloudSyncSettings(cloud: cloud) }
                    }
                    if pending.isEmpty { Text("没有待补录的线路") }
                    else {
                        Button(selected.count == pending.count ? "取消全选" : "全选") {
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
            .navigationTitle("补录徒步")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("补录 \(selected.count) 条") { busy = true }.disabled(selected.isEmpty)
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .overlay { if busy { ProgressView("正在补录…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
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
        } catch { issues = [error.localizedDescription] }
    }
}
