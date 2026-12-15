import SwiftUI
import UniformTypeIdentifiers
import CoreLocation

struct HikingGPXOpenRequest: Hashable {
    let id = UUID()
    let url: URL
}

struct HikingGPXLibraryView: View {
    @ObservedObject var session: HikingRecordingSession
    let onOpenRecording: () -> Void
    var initialURL: URL?
    var embedded = false
    @Environment(\.destinationAPI) private var api
    @Environment(\.hikingPlanningActions) private var planning
    @State private var items: [HikingGPXFiles.Entry] = []
    @State private var search = ""
    @State private var importing = false
    @State private var selection: HikingGPXFiles.Source?
    @State private var rename: HikingGPXFiles.Entry?
    @State private var removing: HikingGPXFiles.Entry?
    @State private var name = ""
    @State private var error: String?
    @State private var input: URL?
    @State private var openEntry: HikingGPXFiles.Entry?
    @State private var openedInitial = false

    private var files: HikingGPXFiles {
        let owner = api?.accountID.map(String.init) ?? "guest"
        return HikingGPXFiles(folder: URL.applicationSupportDirectory.appending(path: "HikingGPX/\(owner)"))
    }

    var body: some View {
        List {
            if search.isEmpty {
                if let api, let account = api.accountID {
                    NavigationLink {
                        HikingPublicationLibrary(api: api, session: session).id(account)
                    } label: { Label("公开线路管理", systemImage: "globe") }
                } else {
                    Button("登录后管理公开线路", systemImage: "globe", action: planning.signIn)
                }
            }
            if input != nil {
                HStack {
                    ProgressView("解析轨迹…")
                    Button("取消") { input = nil; openEntry = nil }
                }
            }
            Section(search.isEmpty ? (api?.accountID == nil ? "访客线路 · 当前设备可见" : "已导入 · 仅本机可见") : "搜索结果") {
                ForEach(items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
                    Button {
                        openEntry = item
                        input = files.original(item)
                    } label: {
                        ImportLibraryRow(entry: item)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).swipeActions {
                        Button("删除", role: .destructive) { removing = item }
                        Button("重命名") { name = item.name; rename = item }.tint(.blue)
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView {
                        Label("导入第一条线路", systemImage: "map")
                    } description: {
                        Text("从文件或健康导入，保存后可以作为参考路线。")
                    } actions: {
                        Button("导入线路") { importing = true }.buttonStyle(.glassProminent)
                    }
                } else if !items.contains(where: { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .navigationTitle(embedded ? "徒步记录" : "我的线路")
        .searchable(text: $search, prompt: "搜索线路")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("导入线路", systemImage: "plus") { importing = true }
                    .accessibilityIdentifier("routes.import")
            }
        }
        .sheet(isPresented: $importing, onDismiss: { openedInitial = true; reload() }) {
            HikingImportFlow(files: files, initialURL: openedInitial ? nil : initialURL) {
                search = ""
                reload()
            }.id(files.folder)
        }
        .onChange(of: files.folder) { _, _ in
            openedInitial = true
            importing = false
            search = ""
            error = nil
        }
        .task(id: files.folder) {
            selection = nil
            input = nil
            openEntry = nil
            rename = nil
            removing = nil
            items = []
            reload()
            if !openedInitial, initialURL != nil { importing = true }
        }
        .task(id: input) {
            guard let url = input else { return }
            let folder = files.folder
            defer { if input == url { input = nil; openEntry = nil } }
            do {
                let source = try await HikingGPXFiles.open(url, entry: openEntry)
                guard !Task.isCancelled, folder == files.folder else { return }
                selection = source
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .navigationDestination(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil; reload() } })) {
            if let selection {
                HikingGPXPreview(session: session, source: selection, files: files,
                                 existing: items.first { $0.digest == selection.entry.digest }, onOpenRecording: onOpenRecording)
            }
        }
        .alert("重命名", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
            TextField("名称", text: $name)
            Button("确定") { perform { try files.rename(item, to: name) } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除本机原始文件？已有续录活动保留。", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("删除文件", role: .destructive) { perform { try files.remove(item) } }
        }
        .alert("文件处理失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(error ?? "") }
    }

    private func reload() { perform {} }
    private func perform(_ action: () throws -> Void) {
        do { try action(); items = try files.list() } catch { self.error = error.localizedDescription }
    }
}

private struct HikingGPXPreview: View {
    @ObservedObject var session: HikingRecordingSession
    let source: HikingGPXFiles.Source
    let files: HikingGPXFiles
    let existing: HikingGPXFiles.Entry?
    let onOpenRecording: () -> Void
    @State private var saved: HikingGPXFiles.Entry?
    @State private var normalized: HikingGPXDocument?
    @State private var routesOnly = false
    @State private var chosenSegment: Int?
    @State private var system: CoordinateSystem = .wgs84
    @State private var error: String?
    @State private var confirm = false
    @State private var markers: [HikingWaypoint] = []
    @State private var lines: [[CLLocationCoordinate2D]] = []
    @State private var selected: HikingWaypoint?
    @State private var length = 0.0

    private var current: HikingGPXFiles.Entry? { saved ?? existing }
    private var sourceSegments: [HikingGPXSegment] { routesOnly ? source.document.routes : source.document.tracks }
    private var key: String { "\(system.rawValue)-\(routesOnly)-\(chosenSegment ?? -1)" }

    var body: some View {
        List {
            Section {
                Picker("原始坐标系", selection: $system) {
                    Text("WGS84").tag(CoordinateSystem.wgs84)
                    Text("GCJ-02").tag(CoordinateSystem.gcj02)
                }.disabled(current != nil)
                if !source.document.routes.isEmpty && !source.document.tracks.isEmpty {
                    Picker("文件内容", selection: $routesOnly) {
                        Text("轨迹").tag(false)
                        Text("路线").tag(true)
                    }
                }
                if sourceSegments.count > 1 {
                    Picker("使用分段", selection: $chosenSegment) {
                        Text("全部分段").tag(nil as Int?)
                        ForEach(sourceSegments.indices, id: \.self) { index in
                            let item = sourceSegments[index]
                            Text("\(index + 1) · \(item.name) · \(item.points.count) 点").tag(Optional(index))
                        }
                    }
                }
                if let current {
                    Text("已保存到本机 · \(current.name)").foregroundStyle(.secondary)
                    ShareLink(item: files.original(current)) { Label("分享 GPX", systemImage: "square.and.arrow.up") }
                } else {
                    Button("保存原件到本机") {
                        do { saved = try files.save(source, system: system) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            if let normalized {
                Section {
                    HikingSavedRouteMap(segments: lines, waypoints: markers, interactive: true,
                                        onSelect: { selected = $0 }, onCluster: { selected = $0.first })
                        .id(key).frame(height: 255).listRowInsets(EdgeInsets())
                    LabeledContent("轨迹长度", value: String(format: "%.2f km", length / 1000))
                    LabeledContent("分段 / 定位点", value: "\(lines.count) / \(lines.reduce(0) { $0 + $1.count })")
                    if let start = normalized.tracks.first?.points.first?.date { LabeledContent("首点时间", value: start.formatted()) }
                    if let end = normalized.tracks.last?.points.last?.date { LabeledContent("末点时间", value: end.formatted()) }
                    if normalized.warnings > 0 { Text("已忽略 \(normalized.warnings) 个无效时间、速度或海拔值。") }
                }
                Section {
                    NavigationLink("导出标准 GPX") { HikingGPXExport(name: source.entry.name, document: normalized) }
                    if lines.contains(where: { $0.count > 1 }) {
                        Button("设为参考路线") {
                            do {
                                try session.selectGPXReference(normalized.reference(name: source.entry.name))
                                onOpenRecording()
                            } catch { self.error = error.localizedDescription }
                        }
                        Button("从这条轨迹继续记录") { confirm = true }.disabled(session.canResume)
                    }
                }
                HikingGPXMarkerList(markers: markers)
            } else if error == nil { ProgressView("正在准备轨迹…") }
        }
        .navigationTitle(source.entry.name)
        .onAppear {
            system = current?.system ?? system
            if source.document.tracks.isEmpty { routesOnly = true }
        }
        .onChange(of: routesOnly) { _, _ in chosenSegment = nil }
        .task(id: key) {
            normalized = nil
            do {
                var input = source.document
                if let chosenSegment, sourceSegments.indices.contains(chosenSegment) {
                    if routesOnly { input.routes = [sourceSegments[chosenSegment]] }
                    else { input.tracks = [sourceSegments[chosenSegment]] }
                }
                let data = try await input.normalized(system: system, routesOnly: routesOnly)
                guard !Task.isCancelled else { return }
                markers = data.markers.enumerated().map { $0.element.waypoint(index: $0.offset) }
                lines = data.tracks.map { $0.points.map(\.coordinate) }
                length = data.length
                normalized = data
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .confirmationDialog("创建续录副本？", isPresented: $confirm, titleVisibility: .visible) {
            Button("创建并进入录制") {
                do {
                    guard let store = session.store, let normalized, !session.canResume else {
                        throw HikingGPXDocument.SourceError.unavailable
                    }
                    let header = try store.createGPXContinuation(normalized)
                    try session.continueFromGPX(header)
                    onOpenRecording()
                } catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("保留历史路径和航点，从新段开始计时与计算里程。开启自动同步时，保存活动后也会同步这些历史数据。")
        }
        .sheet(item: $selected) { point in HikingGPXMarkerDetail(point: point) }
        .alert("无法处理轨迹", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(error ?? "") }
    }
}

struct HikingGPXMarkerList: View {
    let markers: [HikingWaypoint]
    var body: some View {
        if !markers.isEmpty {
            DisclosureGroup("原始航点 · \(markers.count)") {
                ForEach(markers) { marker in HikingGPXMarkerDetail(point: marker) }
            }
        }
    }
}

struct HikingGPXMarkerDetail: View {
    let point: HikingWaypoint
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(point.title).font(.headline)
            if !point.note.isEmpty { Text(point.note) }
            Text(String(format: "%.6f, %.6f", point.coordinate.latitude, point.coordinate.longitude))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if point.createdAt != .distantPast { Text(point.createdAt.formatted()).font(.caption) }
        }
    }
}
