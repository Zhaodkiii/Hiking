import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class HikingImportInbox {
    var active = false
    var pending: [URL] = []
}

struct HikingImportFlow: View {
    @Environment(HikingImportInbox.self) private var inbox
    @State private var exitPrompt = false
    @State private var guide = false
    @State private var saveErrors = [String]()
    let session: HikingRecordingSession
    @Environment(\.hikingActivityCloudSync) private var cloud
    let files: HikingGPXFiles
    let initialURL: URL?
    let openDetail: (HikingGPXFiles.Entry) -> Void
    let setReference: (HikingPublishedReference) throws -> Void
    @State private var referenceError: String?
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sources = [HikingGPXFiles.Source]()
    @State private var saved = [HikingGPXFiles.Entry]()
    @State private var warnings = [String]()
    @State private var picking = false
    @State private var health = false
    @State private var busy = false
    @State private var saving = false
    @State private var added = 0
    @State private var started = false
    @State private var job: Task<Void, Never>?
    @State private var previewID: UUID?
    @State private var progress = ""
    private let green = Color.hikingPine
    private var choosing: Bool { sources.isEmpty && saved.isEmpty && warnings.isEmpty && saveErrors.isEmpty && !busy }

    var body: some View {
        NavigationStack {
            Group {
                if busy {
                    VStack(spacing: 24) {
                        ProgressView(progress)
                        if !saving { Button("停止读取") { job?.cancel() } }
                    }
                } else if !saved.isEmpty && sources.isEmpty {
                    result
                } else if choosing {
                    choices
                } else {
                    review
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(saved.isEmpty || !sources.isEmpty ? "导入线路" : "导入完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") {
                        if sources.isEmpty { dismiss() } else { exitPrompt = true }
                    }.disabled(busy)
                }
            }
            .navigationDestination(isPresented: $guide) {
                List {
                    Section("在其他 App 中") {
                        Label("打开 GPX、KML 或 KMZ 文件", systemImage: "1.circle")
                        Label("轻点分享，选择本应用", systemImage: "2.circle")
                        Label("核对轨迹后保存到我的线路", systemImage: "3.circle")
                    }
                    Text("找不到应用时，请在分享菜单中轻点「更多」。请分享文件，网页链接不能直接导入。")
                    Button("改从文件选择", systemImage: "folder") { guide = false; picking = true }
                }.navigationTitle("从其他 App 打开")
            }
            .navigationDestination(isPresented: $health) {
                WorkoutImportView(capacity: 20 - sources.count) { workouts, reader in
                    health = false
                    read(workouts.map { .workout($0, reader) })
                }
            }
            .navigationDestination(item: $previewID) { id in
                if let source = sources.first(where: { $0.id == id }) {
                    ImportRoutePreview(source: source, history: purpose(id), single: sources.count == 1 && warnings.isEmpty && saveErrors.isEmpty,
                                       rename: { value in
                        if let index = sources.firstIndex(where: { $0.id == id }) {
                            sources[index].entry.name = HikingGPXFiles.safeName(value)
                        }
                    }, save: { previewID = nil; save() })
                }
            }
        }
        .tint(green)
        .presentationDetents(choosing && !health && !guide ? [.medium, .large] : [.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy || !sources.isEmpty)
        .alert("暂时无法设为参考路线", isPresented: Binding(get: { referenceError != nil }, set: { if !$0 { referenceError = nil } })) {
            Button("好") {}
        } message: { Text(referenceError ?? "") }
        .confirmationDialog("退出后将清空待导入列表，原文件不受影响。", isPresented: $exitPrompt, titleVisibility: .visible) {
            Button("退出导入", role: .destructive) { dismiss() }
            Button("继续核对", role: .cancel) {}
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: ["gpx","kml","kmz"].compactMap {
            UTType(filenameExtension: $0)
        }, allowsMultipleSelection: true) { result in
            do { read(try result.get().map { .file($0) }) }
            catch CocoaError.userCancelled { return }
            catch { warnings.append(error.localizedDescription) }
        }
        .onAppear {
            inbox.active = true
            if !started, let initialURL { started = true; read([.file(initialURL)]) }
        }
        .onChange(of: inbox.pending) { _, _ in receiveShares() }
        .onChange(of: busy) { _, running in if !running { receiveShares() } }
        .onDisappear { job?.cancel(); inbox.active = false; inbox.pending.removeAll() }
    }

    private func receiveShares() {
        guard !busy, !inbox.pending.isEmpty else { return }
        let urls = inbox.pending
        inbox.pending.removeAll()
        guide = false
        health = false
        previewID = nil
        if sources.isEmpty { saved = []; added = 0; warnings = []; saveErrors = [] }
        read(urls.map(Input.file))
    }

    private var choices: some View {
        ScrollView {
            VStack(spacing: 16) {
            choice("从文件导入", "GPX、KML、KMZ · 最多 20 项", "folder.fill", .blue) { picking = true }
            choice("从健康导入", "体能训练与路线", "heart.fill", .pink) { health = true }
            choice("从其他 App 打开", "微信、网盘或其他户外 App", "square.and.arrow.up", green) { guide = true }
            privacy
            }.padding()
        }.scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center, for: .alignment)
    }

    private func choice(_ title: String, _ detail: String, _ icon: String, _ tint: Color,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title).foregroundStyle(tint).frame(width: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }.padding().background(.background, in: .rect(cornerRadius: 20))
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityHint(detail)
    }

    private var messages: some View {
        ForEach(warnings.indices, id: \.self) { i in
            Label(warnings[i], systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var privacy: some View {
        Label(files.folder.lastPathComponent == "guest" ? "仅保存在本机访客空间" : "保存到本机「我的线路」，不会公开", systemImage: "lock")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func purpose(_ id: UUID) -> Binding<Bool> {
        Binding(get: { sources.first { $0.id == id }?.entry.importAsHistory == true }, set: { value in
            if let i = sources.firstIndex(where: { $0.id == id }) { sources[i].entry.importAsHistory = value }
        })
    }

    private var review: some View {
        List {
            Section {
                ForEach(sources) { source in
                    VStack {
                        HStack {
                            Button { previewID = source.id } label: {
                                ImportLibraryRow(entry: source.entry)
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button { sources.removeAll { $0.id == source.id } } label: {
                                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("移除" + source.entry.name)
                        }
                        HistoryPurposePicker(history: purpose(source.id))
                    }
                }
                Menu {
                    Button("从文件导入", systemImage: "folder") { picking = true }
                    Button("从 Apple 健康选择", systemImage: "heart.fill") { health = true }
                    Button("从其他 App 打开", systemImage: "square.and.arrow.up") { guide = true }
                } label: {
                    Label(sources.isEmpty ? "重新选择" : "继续添加", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.disabled(sources.count >= 20)
            } header: {
                Text(sources.isEmpty ? "没有待保存的线路" : "核对 \(sources.count) 条线路")
                    .font(.title2.bold()).foregroundStyle(.primary)
            } footer: {
                if !sources.isEmpty { Text("轻点线路可查看地图、路点并修改名称。") }
            }
            if !saved.isEmpty {
                Section("已保存 \(saved.count) 条") {
                    ForEach(saved) { entry in ImportLibraryRow(entry: entry) }
                }
            }
            if !saveErrors.isEmpty {
                Section("保存提示") {
                    ForEach(saveErrors.indices, id: \.self) { Text(saveErrors[$0]).font(.footnote) }
                }
            }
            if !warnings.isEmpty { Section("未加入 · \(warnings.count) 项") { messages } }
        }
        .safeAreaInset(edge: .bottom) {
            if !sources.isEmpty {
                VStack {
                    privacy
                    Button { save() } label: {
                        Text(saveErrors.isEmpty ? "保存 \(sources.count) 条线路" : "重试保存 \(sources.count) 条线路")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                    }.buttonStyle(.glassProminent).controlSize(.large)
                }.padding().background(.bar)
            }
        }
    }

    private var result: some View {
        List {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(green).font(.system(size: 55))
                Text("已导入 \(saved.count) 条线路").font(.title.bold())
                Label(files.folder.lastPathComponent == "guest" ? "已保存到本机访客空间" : "已保存到我的线路，仅自己可见", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
            if added > 0 {
                Label("已计入 \(added) 次历史徒步", systemImage: "figure.hiking")
                if let cloud, cloud.accountID != nil, !cloud.isEnabled {
                    NavigationLink("自动同步已暂停，前往设置") { HikingCloudSyncSettings(cloud: cloud) }
                }
            }
            if let first = saved.first, let summary = first.summary {
                Button {
                    openDetail(first)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HikingSavedRouteMap(segments: summary.lines, waypoints: [], interactive: false,
                                            onSelect: { _ in }, onCluster: { _ in })
                            .frame(height: 172).clipShape(.rect(cornerRadius: 16)).allowsHitTesting(false)
                        HStack {
                            Text(first.name).font(.headline)
                            Spacer()
                            Text("查看详情").font(.subheadline).foregroundStyle(green)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(green)
                        }
                        Text("\(summary.km) · \(summary.climb)").font(.subheadline).foregroundStyle(.secondary)
                        HikingTrackQualityNotice(gaps: summary.gapCount ?? 0, health: first.workoutID != nil)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if saved.count > 1 {
                ForEach(saved.dropFirst()) { entry in
                    Button { openDetail(entry); dismiss() } label: {
                        ImportLibraryRow(entry: entry)
                    }.buttonStyle(.plain)
                }
            }
            if saved.count == 1, let entry = saved.first {
                Button("设为参考路线", systemImage: "location.north.line") { useReference(entry) }
            } else {
                Text("打开详情可设为参考路线。").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            ForEach(saveErrors.indices, id: \.self) { Text(saveErrors[$0]).font(.footnote) }
            messages
        }
        .safeAreaInset(edge: .bottom) {
            VStack {
                Button { dismiss() } label: { Text("查看我的线路").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                Button { saved = []; added = 0; warnings = []; saveErrors = [] } label: { Text("继续导入").frame(maxWidth: .infinity) }.buttonStyle(.glass)
            }.controlSize(.large).padding()
        }
    }

    private func useReference(_ entry: HikingGPXFiles.Entry) {
        guard !busy else { return }
        progress = "正在准备参考路线"
        busy = true
        job = Task {
            defer { busy = false }
            do {
                let source = try await HikingGPXFiles.open(files.original(entry), entry: entry)
                let document = try await source.document.normalized(system: entry.system, routesOnly: source.document.tracks.isEmpty)
                try Task.checkCancellation()
                try setReference(document.reference(name: entry.name, libraryID: entry.id))
                dismiss()
            } catch {
                if !Task.isCancelled { referenceError = error.localizedDescription }
            }
        }
    }

    private enum Input {
        case file(URL), workout(HikingWorkout, HikingHealthReader)
        var title: String {
            switch self {
            case .file(let url): url.lastPathComponent
            case .workout(let workout, _): workout.name
            }
        }
    }

    private func read(_ inputs: [Input]) {
        guard !busy, !inputs.isEmpty else { return }
        guard inputs.count <= 20 else { warnings.append(HikingImportError.limit.localizedDescription); return }
        busy = true
        job = Task {
            defer { busy = false }
            do {
                let known = try files.list()
                for (i, input) in inputs.enumerated() {
                    if Task.isCancelled { return }
                    progress = "正在读取 \(i + 1) / \(inputs.count)"
                    do {
                        let source: HikingGPXFiles.Source
                        switch input {
                        case .file(let url): source = try await HikingGPXFiles.imported(url)
                        case .workout(let workout, let reader): source = try await reader.read(workout)
                        }
                        try Task.checkCancellation()
                        guard try HikingGPXFiles.validateImport(source, pending: sources, known: known) else {
                            warnings.append("\(input.title) 已存在，已跳过。")
                            continue
                        }
                        var candidate = source
                        switch input {
                        case .workout(let workout, _):
                            candidate.entry.importAsHistory = ["步行", "徒步"].contains(workout.kind)
                        case .file:
                            let lines = source.document.tracks.isEmpty ? source.document.routes : source.document.tracks
                            candidate.entry.importAsHistory = lines.contains { $0.points.contains { $0.date != nil } }
                        }
                        sources.append(candidate)
                    } catch {
                        if Task.isCancelled { return }
                        warnings.append("\(input.title) · \(error.localizedDescription)")
                    }
                }
                if !Task.isCancelled, sources.count == 1, warnings.isEmpty, saveErrors.isEmpty {
                    previewID = sources.first?.id
                }
            } catch { warnings.append(error.localizedDescription) }
        }
    }

    private func save() {
        guard !busy else { return }
        progress = "正在保存到我的线路"
        busy = true
        saving = true
        job = Task {
            defer { saving = false; busy = false; refresh() }
            let receipt = await files.commitImport(sources)
            guard !Task.isCancelled else { return }
            saved.append(contentsOf: receipt.saved)
            sources = receipt.retry
            saveErrors = receipt.errors
            let history = receipt.saved.filter(\.automaticHistory)
            if !history.isEmpty {
                progress = "正在生成徒步记录"
                let previous = Set(session.records.map(\.id))
                let issues = await session.addHistory(history, files: files)
                let owner = files.folder.lastPathComponent
                let ids = Set(history.map { HikingHistoryImport.identifier($0, owner: owner) })
                added += session.records.filter { ids.contains($0.id) && !previous.contains($0.id) }.count
                saveErrors.append(contentsOf: issues)
            }
        }
    }
}
