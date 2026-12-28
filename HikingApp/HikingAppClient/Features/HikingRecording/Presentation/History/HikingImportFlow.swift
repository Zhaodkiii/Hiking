import SwiftUI
import UniformTypeIdentifiers
import HealthKit

@MainActor @Observable final class HikingImportInbox {
    var active = false
    var pending: [URL] = []
}

struct HikingImportFlow: View {
    @Environment(HikingImportInbox.self) private var inbox
    @State private var saveErrors = [String]()
    let files: HikingGPXFiles
    let initialURL: URL?
    let openDetail: (HikingGPXFiles.Entry) -> Void
    let setReference: (HikingPublishedReference) throws -> Void
    @State private var referenceError: String?
    let refresh: ([HikingGPXFiles.Entry]) -> Void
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
    @State private var progress = ""
    private let green = Color.hikingPine
    private var choosing: Bool { sources.isEmpty && saved.isEmpty && warnings.isEmpty && saveErrors.isEmpty && !busy }

    var body: some View {
        NavigationStack {
            Group {
                if busy {
                    VStack(spacing: 24) {
                        ProgressView(progress)
                        if !saving { Button(L10n.ui("停止读取")) { job?.cancel() } }
                    }
                } else if choosing {
                    choices
                } else if sources.count == 1, let source = sources.first, source.entry.workoutID == nil,
                          warnings.isEmpty, saveErrors.isEmpty {
                    ImportRoutePreview(source: source, rename: { value in
                        sources[0].entry.name = HikingGPXFiles.safeName(value)
                    }, save: save, follow: { follow(source) })
                } else {
                    issues
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(choosing ? L10n.ui("导入") : L10n.ui("路线预览"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.ui("关闭"), systemImage: "xmark") {
                        dismiss()
                    }.disabled(busy)
                }
            }
            .navigationDestination(isPresented: $health) {
                WorkoutImportView(known: Set((try? files.list().compactMap(\.workoutID)) ?? [])) { workouts, reader in
                    health = false
                    read(workouts.map { .workout($0, reader) })
                }
            }
        }
        .tint(green)
        .presentationDetents(choosing && !health ? [.medium, .large] : [.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy)
        .alert(L10n.ui("暂时无法跟走"), isPresented: Binding(get: { referenceError != nil }, set: { if !$0 { referenceError = nil } })) {
            Button(L10n.ui("好")) {}
        } message: { Text(referenceError ?? "") }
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
        health = false
        read(urls.map(Input.file))
    }

    private var choices: some View {
        ScrollView {
            VStack(spacing: 16) {
            choice(L10n.ui("Apple 健康"), L10n.ui("导入活动，只有徒步计入徒步统计"), "heart.fill", .pink) { health = true }
            choice(L10n.ui("路线文件"), L10n.ui("GPX、KML、KMZ · 最多 20 项"), "folder.fill", green) { picking = true }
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
        Label(files.folder.lastPathComponent == "guest" ? L10n.ui("仅保存在本机访客空间") : L10n.ui("仅自己可见，徒步记录遵循自动同步设置"), systemImage: "lock")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var issues: some View {
        List {
            if !saved.isEmpty { Text(L10n.ui("已保存 {1} 项", "\(saved.count)")) }
            messages
            ForEach(saveErrors.indices, id: \.self) { Text(saveErrors[$0]) }
            if !sources.isEmpty {
                Button(L10n.ui("重试保存 {1} 项", "\(sources.count)"), action: save)
            } else {
                Button(L10n.ui("完成")) { dismiss() }
            }
        }
    }

    private func follow(_ source: HikingGPXFiles.Source) {
        guard !busy else { return }
        progress = L10n.ui("正在载入路线")
        busy = true
        job = Task {
            defer { busy = false }
            do {
                let doc = try await source.document.normalized(system: source.entry.system, routesOnly: source.document.tracks.isEmpty)
                try Task.checkCancellation()
                try setReference(doc.reference(name: source.entry.name))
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
            let originalCount = sources.count
            defer {
                if Task.isCancelled { sources.removeLast(sources.count - originalCount) }
                busy = false
                if !Task.isCancelled, !sources.isEmpty,
                   inputs.count > 1 || sources.count > 1 || sources.first?.entry.workoutID != nil || !warnings.isEmpty {
                    save()
                }
            }
            do {
                let known = try files.list()
                for (i, input) in inputs.enumerated() {
                    if Task.isCancelled { return }
                    progress = L10n.ui("正在读取 {1} / {2}", "\(i + 1)", "\(inputs.count)")
                    do {
                        let source: HikingGPXFiles.Source
                        switch input {
                        case .file(let url): source = try await HikingGPXFiles.imported(url)
                        case .workout(let workout, let reader): source = try await reader.read(workout)
                        }
                        try Task.checkCancellation()
                        guard try HikingGPXFiles.validateImport(source, pending: sources, known: known) else {
                            warnings.append(L10n.ui("{1} 已存在，已跳过。", "\(input.title)"))
                            continue
                        }
                        var candidate = source
                        switch input {
                        case .workout(let workout, _):
                            candidate.entry.importAsHistory = workout.activity.workoutActivityType == .hiking
                        case .file:
                            candidate.entry.importAsHistory = false
                        }
                        sources.append(candidate)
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
        progress = L10n.ui("正在保存")
        busy = true
        saving = true
        job = Task {
            defer { saving = false; busy = false }
            let receipt = await files.commitImport(sources)
            guard !Task.isCancelled else { return }
            saved.append(contentsOf: receipt.saved)
            sources = receipt.retry
            saveErrors = receipt.errors
            refresh(receipt.saved)
            if sources.isEmpty && warnings.isEmpty && saveErrors.isEmpty {
                if saved.count == 1, let entry = saved.first, entry.workoutID == nil { openDetail(entry) }
                dismiss()
            }
        }
    }
}
