import SwiftUI
import HealthKit

struct WorkoutImportView: View {
    let known: Set<UUID>
    var capacity = 20
    let accept: ([HikingWorkout], HikingHealthReader) -> Void
    @Environment(\.openURL) private var openURL
    @State private var reader = HikingHealthReader()
    @State private var records = [HikingWorkout]()
    @State private var selected = Set<UUID>()
    @State private var kind = "全部"
    @State private var loading = false
    @State private var requested = false
    @State private var more = true
    @State private var problem: String?
    @State private var query: Task<Void, Never>?

    private var filtered: [HikingWorkout] {
        records.filter { !$0.routes.isEmpty && !known.contains($0.id) && (kind == "全部" || $0.kind == kind) }
    }

    var body: some View {
        workouts.navigationTitle(L10n.ui("选择活动")).navigationBarTitleDisplayMode(.inline)
            .onAppear { if !requested { fetch(first: true) } }
            .onDisappear { query?.cancel() }
    }

    private var workouts: some View {
        List {
            Section {
                Picker(L10n.ui("运动类型"), selection: $kind) {
                    ForEach(["全部","徒步","步行","跑步","骑行","其他"], id: \.self) { Text(L10n.ui($0)) }
                }
                Button(L10n.ui("全选当前列表（最多 20 项）")) {
                    selected.formUnion(filtered.lazy.map(\.id).filter { !selected.contains($0) }.prefix(max(0, capacity - selected.count)))
                }
            }
            if let problem { Text(problem) }
            if records.isEmpty && !loading {
                Text(L10n.ui("没有可读取的训练。请确认健康中已有训练，并允许读取体能训练和训练路线。"))
                Button(L10n.ui("打开设置")) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                Button(L10n.ui("重新读取")) { fetch(first: true) }
            } else if filtered.isEmpty && !loading {
                Text(L10n.ui("没有新的可用轨迹，请更改筛选或查看更早的活动。"))
            }
            ForEach(filtered) { item in
                Button {
                    if !selected.insert(item.id).inserted { selected.remove(item.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(selected.contains(item.id) ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.ui(item.kind) + String(item.name.dropFirst(item.kind.count))).font(.headline)
                            Text(item.routes.isEmpty ? L10n.ui("无可读取的路线") :
                                String(format: "%.2f km · ", item.meters/1000) + Duration.seconds(item.activity.duration).formatted(.time(pattern: .hourMinuteSecond)))
                                .foregroundStyle(.secondary)
                        }
                    }
                }.disabled(item.routes.isEmpty || (selected.count >= capacity && !selected.contains(item.id)))
            }
            if loading { ProgressView() }
            else if more && !records.isEmpty { Button(L10n.ui("加载更早的活动")) { fetch(first: false) }.onAppear { if !filtered.isEmpty && problem == nil { fetch(first: false) } } }
        }
        .safeAreaInset(edge: .bottom) {
            Button { accept(records.filter { selected.contains($0.id) }, reader) } label: {
                Text(L10n.ui("导入 {1} 条活动", "\(selected.count)")).frame(maxWidth: .infinity)
            }.buttonStyle(.glassProminent).controlSize(.large).disabled(selected.isEmpty).padding()
        }
    }

    private func fetch(first: Bool) {
        guard !loading else { return }
        problem = nil
        loading = true
        query = Task {
            defer { loading = false }
            do {
                if first { try await reader.authorize() }
                let items = try await reader.page(before: first ? nil : records.last?.activity.startDate)
                try Task.checkCancellation()
                if first { records = []; selected = [] }
                records += items
                more = items.count == 30
                requested = true
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
