import SwiftUI
import HealthKit

struct WorkoutImportView: View {
    var capacity = 20
    let accept: ([HikingWorkout], HikingHealthReader) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var reader = HikingHealthReader()
    @State private var records = [HikingWorkout]()
    @State private var selected = Set<UUID>()
    @State private var kind = "全部"
    @State private var distance = 0.0
    @State private var byDistance = false
    @State private var loading = false
    @State private var requested = false
    @State private var more = true
    @State private var problem: String?
    @State private var query: Task<Void, Never>?

    private var filtered: [HikingWorkout] {
        let subset = records.filter { (kind == "全部" || $0.kind == kind) && $0.meters >= distance * 1000 }
        return byDistance ? subset.sorted { $0.meters > $1.meters } : subset
    }

    var body: some View {
        Group {
            if requested { workouts } else { permission }
        }
        .navigationTitle(requested ? "选择训练" : "")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { query?.cancel() }
    }

    private var permission: some View {
        VStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "heart.fill").font(.system(size: 50)).foregroundStyle(.pink)
                        .frame(width: 100, height: 100).background(.background, in: .rect(cornerRadius: 24))
                    Text("从健康导入").font(.largeTitle.bold())
                    Text("选择有 GPS 路线的体能训练。").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 20) {
                        Label { Text("体能训练") } icon: { Image(systemName: "figure.hiking").foregroundStyle(.green) }.font(.headline)
                        Text("读取运动类型、时间和距离").foregroundStyle(.secondary)
                        Divider()
                        Label { Text("体能训练路线") } icon: { Image(systemName: "map").foregroundStyle(.blue) }.font(.headline)
                        Text("读取所选训练的 GPS 轨迹").foregroundStyle(.secondary)
                    }.padding().background(.background, in: .rect(cornerRadius: 20))
                    Label("仅请求读取权限，不写入健康数据", systemImage: "lock").foregroundStyle(.secondary)
                    if let problem { Text(problem) }
                }.padding()
            }
            Button { fetch(first: true) } label: { Text(loading ? "读取中…" : "下一步").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.large).disabled(loading)
            Button("暂不导入") { dismiss() }.padding()
        }.padding(.horizontal).background(Color(uiColor: .systemGroupedBackground))
    }

    private var workouts: some View {
        List {
            Section {
                Picker("运动类型", selection: $kind) {
                    ForEach(["全部","徒步","步行","跑步","骑行","其他"], id: \.self) { Text($0) }
                }
                Picker("排序", selection: $byDistance) {
                    Text("日期").tag(false)
                    Text("距离").tag(true)
                }.pickerStyle(.segmented)
                LabeledContent("最短距离", value: "\(Int(distance)) km")
                Slider(value: $distance, in: 0...20, step: 1) { Text("最短距离") }
            }
            if let problem { Text(problem) }
            if records.isEmpty && !loading {
                Text("没有可读取的训练。请确认健康中已有训练，并允许读取体能训练和训练路线。")
                Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                Button("重新读取") { fetch(first: true) }
            } else if filtered.isEmpty {
                Text("当前筛选下没有训练。")
            }
            ForEach(filtered) { item in
                Button {
                    if !selected.insert(item.id).inserted { selected.remove(item.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(selected.contains(item.id) ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.name).font(.headline)
                            Text(item.routes.isEmpty ? "无可读取的路线" :
                                String(format: "%.2f km · ", item.meters/1000) + Duration.seconds(item.activity.duration).formatted(.time(pattern: .hourMinuteSecond)))
                                .foregroundStyle(.secondary)
                        }
                    }
                }.disabled(item.routes.isEmpty || (selected.count >= capacity && !selected.contains(item.id)))
            }
            if loading { ProgressView() }
            else if more && !records.isEmpty { Button("加载更早的训练") { fetch(first: false) } }
        }
        .safeAreaInset(edge: .bottom) {
            Button { accept(records.filter { selected.contains($0.id) }, reader) } label: {
                Text("添加到待导入 · \(selected.count)").frame(maxWidth: .infinity)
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
