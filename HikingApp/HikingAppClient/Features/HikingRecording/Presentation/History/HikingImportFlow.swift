import SwiftUI
import UniformTypeIdentifiers

struct HikingImportFlow: View {
    let files: HikingGPXFiles
    let initialURL: URL?
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sources = [HikingGPXFiles.Source]()
    @State private var saved = [HikingGPXFiles.Entry]()
    @State private var warnings = [String]()
    @State private var picking = false
    @State private var health = false
    @State private var busy = false
    @State private var saving = false
    @State private var started = false
    @State private var job: Task<Void, Never>?
    @State private var previewID: UUID?
    @State private var page: UUID?
    @State private var progress = ""
    private let green = Color(red: 0, green: 0.40, blue: 0.28)
    private var choosing: Bool { sources.isEmpty && saved.isEmpty && warnings.isEmpty && !busy }

    var body: some View {
        NavigationStack {
            Group {
                if busy {
                    VStack(spacing: 24) {
                        ProgressView(progress)
                        if !saving { Button("停止读取") { job?.cancel() } }
                    }
                } else if !saved.isEmpty {
                    result
                } else if choosing {
                    choices
                } else {
                    review
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(saved.isEmpty ? "导入线路" : "导入完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.disabled(saving)
                }
                if !choosing && saved.isEmpty && !busy {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("继续添加", systemImage: "plus") {
                            Button("从文件导入", systemImage: "folder") { picking = true }
                            Button("从健康导入", systemImage: "heart.fill") { health = true }
                        }
                    }
                }
            }
            .navigationDestination(isPresented: $health) {
                WorkoutImportView { workouts, reader in
                    health = false
                    read(workouts.map { .workout($0, reader) })
                }
            }
            .navigationDestination(item: $previewID) { id in
                if let source = sources.first(where: { $0.id == id }) { ImportRoutePreview(source: source) }
            }
        }
        .tint(green)
        .presentationDetents(choosing && !health ? [.medium, .large] : [.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(saving || !sources.isEmpty)
        .fileImporter(isPresented: $picking, allowedContentTypes: ["gpx","kml","kmz"].compactMap {
            UTType(filenameExtension: $0)
        }, allowsMultipleSelection: true) { result in
            do { read(try result.get().map { .file($0) }) }
            catch { warnings.append(error.localizedDescription) }
        }
        .onAppear {
            if !started, let initialURL { started = true; read([.file(initialURL)]) }
        }
        .onDisappear { job?.cancel() }
    }

    private var choices: some View {
        ScrollView {
            VStack(spacing: 16) {
            choice("从文件导入", "GPX、KML、KMZ", "folder.fill", .blue) { picking = true }
            choice("从健康导入", "体能训练与路线", "heart.fill", .pink) { health = true }
            Label(files.folder.lastPathComponent == "guest" ? "仅保存在本机访客空间" : "导入后仅自己可见", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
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

    private var review: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("待导入  \(sources.count)").font(.title2.bold()).padding(.horizontal)
                if !sources.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(sources) { source in
                                ImportTile(entry: source.entry) { previewID = source.id } remove: {
                                    sources.removeAll { $0.id == source.id }
                                }
                                .containerRelativeFrame(.horizontal) { length, _ in
                                    min(420, sources.count == 1 ? length : length * 0.76)
                                }
                            }
                        }.scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, 16, for: .scrollContent)
                    .scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned).scrollPosition(id: $page)
                    if sources.count > 1 {
                        Text("\((sources.firstIndex { $0.id == page } ?? 0) + 1) / \(sources.count)")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                    LabeledContent("保存到", value: "我的线路").padding()
                        .background(.background, in: .rect(cornerRadius: 18)).padding(.horizontal)
                    Label(files.folder.lastPathComponent == "guest" ? "仅保存在本机访客空间" : "仅保存在本机，只有自己可见", systemImage: "lock").font(.footnote)
                        .foregroundStyle(.secondary).padding(.horizontal)
                }
                VStack(alignment: .leading, spacing: 10) { messages }.padding(.horizontal)
                if sources.isEmpty { choices }
            }.padding(.vertical)
        }
        .safeAreaInset(edge: .bottom) {
            if !sources.isEmpty {
                Button { save() } label: {
                    Text("导入 \(sources.count) 条线路").font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                }.buttonStyle(.glassProminent).controlSize(.large).padding()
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
            ForEach(saved) { entry in
                HStack {
                    ImportLibraryRow(entry: entry)
                    Spacer()
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            messages
        }
        .safeAreaInset(edge: .bottom) {
            VStack {
                Button { dismiss() } label: { Text("查看我的线路").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                Button { saved = []; warnings = [] } label: { Text("继续导入").frame(maxWidth: .infinity) }.buttonStyle(.glass)
            }.controlSize(.large).padding()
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
        warnings = []
        guard inputs.count + sources.count <= 20 else { warnings = [HikingImportError.limit.localizedDescription]; return }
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
                        if (known + sources.map(\.entry)).contains(where: {
                            $0.digest == source.entry.digest || ($0.workoutID != nil && $0.workoutID == source.entry.workoutID)
                        }) {
                            warnings.append("\(input.title) 已存在，已跳过。")
                            continue
                        }
                        let batch = sources + [source]
                        guard batch.reduce(0, { $0 + $1.bytes.count }) <= HikingGPXDocument.privateLimit,
                              batch.reduce(0, { $0 + ($1.entry.summary?.count ?? 0) }) <= 200_000 else {
                            throw HikingImportError.limit
                        }
                        sources.append(source)
                    } catch {
                        if Task.isCancelled { return }
                        warnings.append("\(input.title) · \(error.localizedDescription)")
                    }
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
            do {
                saved = try await files.storeImports(sources)
                sources.removeAll()
            } catch { warnings.append(error.localizedDescription) }
        }
    }
}
