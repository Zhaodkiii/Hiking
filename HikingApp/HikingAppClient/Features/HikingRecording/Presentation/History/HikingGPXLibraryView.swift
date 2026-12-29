import SwiftUI
import UniformTypeIdentifiers
import CoreLocation

struct HikingGPXOpenRequest: Hashable {
    let id = UUID()
    let url: URL
}

struct HikingLibraryPreview: Hashable {
    let source: HikingGPXFiles.Source
    let files: HikingGPXFiles

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.files.folder == rhs.files.folder && lhs.source.id == rhs.source.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(files.folder)
        hasher.combine(source.id)
    }
}

struct HikingGPXLibraryView: View {
    @ObservedObject var session: HikingRecordingSession
    let onOpenRecording: () -> Void
    var initialURL: URL?
    var embeddedSearch = ""
    var openPreview: ((HikingLibraryPreview) -> Void)?
    private var embedded: Bool { openPreview != nil }
    var startImport = false
    @State private var openReference = false
    @State private var importedDetail: HikingGPXFiles.Entry?
    @Environment(\.destinationAPI) private var api
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.hikingActivityCloudSync) private var cloud
    @State private var items: [HikingGPXFiles.Entry] = []
    @State private var search = ""
    @State private var importing = false
    @State private var converting = false
    @State private var selection: HikingGPXFiles.Source?
    @State private var rename: HikingGPXFiles.Entry?
    @State private var removing: HikingGPXFiles.Entry?
    @State private var name = ""
    @State private var input: URL?
    @State private var openEntry: HikingGPXFiles.Entry?
    @State private var openedInitial = false

    private var files: HikingGPXFiles {
        .library(owner: api?.accountID)
    }

    @State private var remote: [HikingOwnedRoute] = []
    @State private var index = HikingLibraryIndex(local: [], remote: [], owner: nil, verified: false)
    @State private var verified = false
    @State private var message: String?
    @State private var focused: HikingGPXFiles.Entry?
    @State private var editingRoute: HikingOwnedRoute?
    @State private var withdrawing: HikingOwnedRoute?
    @State private var pending = false
    @State private var request = UUID()
    @ObservedObject private var queue = HikingPublicationCoordinator.shared
    @State private var showMap = false
    @State private var query = HikingLibraryQuery()
    @State private var referenceID: UUID?
    @ObservedObject private var publisher = QuickRoutePublisher.shared
    @State private var activities = false
    @Environment(\.appFeedback) private var feedback
    @State private var importedNotice: String?
    @State private var undoBatch: [HikingGPXFiles.Entry] = []
    @State private var undoFolder: URL?
    @State private var noticeID = UUID()

    // Hold off creating history and enrolling it in cloud sync during the undo window.
    // The saved file's importAsHistory flag also resumes the work after an app restart.
    private func finishImport(undo: Bool = false) {
        let batch = undoBatch
        undoBatch = []
        importedNotice = nil
        guard !batch.isEmpty, undoFolder == files.folder else { return }
        let library = files
        if undo {
            perform {
                let current = try library.list()
                for item in batch where current.contains(where: { $0.id == item.id && $0.digest == item.digest }) {
                    try library.remove(item)
                }
            }
        } else {
            let history = batch.filter(\.automaticHistory)
            if !history.isEmpty {
                Task {
                    let issues = await session.addHistory(history, files: library)
                    if library.folder == files.folder, !issues.isEmpty {
                        session.historyImportIssues = issues
                        feedback.error(issues.joined(separator: "\n"), title: L10n.ui("线路处理失败"), source: "recording.import")
                    }
                }
            }
        }
    }

    private var importUndoBar: some View {
        HStack {
            Label(importedNotice ?? "", systemImage: "checkmark.circle.fill")
            Button(L10n.ui("撤销")) { finishImport(undo: true) }.fontWeight(.semibold).frame(minHeight: 44)
        }
        .padding().background(.regularMaterial, in: Capsule()).padding(.bottom, 12)
        .task(id: noticeID) {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { finishImport() }
        }
        .onDisappear { finishImport() }
    }

    private var activityList: some View {
        let workouts = items.filter { $0.workoutID != nil }
        let linked = Set(workouts.map { HikingHistoryImport.identifier($0, owner: files.folder.lastPathComponent).lowercased() })
        let records = session.records.filter { !linked.contains($0.id.lowercased()) }
        return List {
            ForEach(workouts.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                .sorted { ($0.summary?.workoutStart ?? $0.date) > ($1.summary?.workoutStart ?? $1.date) }) { item in
                NavigationLink { detail(item) } label: {
                    ImportLibraryRow(entry: item, visibility: index.visibilityState(item.id))
                }
            }
            ForEach(records.filter { search.isEmpty || $0.activity.localizedCaseInsensitiveContains(search) || L10n.ui($0.activity).localizedCaseInsensitiveContains(search) }) { record in
                NavigationLink {
                    HikingSavedActivityView(session: session, record: record, onOpenRecording: onOpenRecording)
                } label: {
                    VStack(alignment: .leading) {
                        Text(L10n.ui(record.activity)).font(.headline)
                        Text(record.startedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                }
            }
        }.overlay {
            if records.isEmpty && workouts.isEmpty { ContentUnavailableView(L10n.ui("还没有活动"), systemImage: "figure.hiking") }
        }
    }

    private func load(_ item: HikingGPXFiles.Entry, reference: Bool = false) {
        referenceID = reference ? item.id : nil
        openEntry = item
        input = files.original(item)
    }

    private func embeddedList(search: String) -> some View {
        List {
            if input != nil {
                HStack {
                    ProgressView(L10n.ui("解析轨迹…"))
                    Button(L10n.ui("取消")) { input = nil; openEntry = nil }
                }
            }
            Section(search.isEmpty ? (api?.accountID == nil ? L10n.ui("访客线路 · 当前设备可见") : L10n.ui("已导入 · 仅本机可见")) : L10n.ui("搜索结果")) {
                ForEach(items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
                    Button {
                        load(item)
                    } label: {
                        ImportLibraryRow(entry: item)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).swipeActions {
                        Button(L10n.ui("删除"), role: .destructive) { removing = item }
                        Button(L10n.ui("重命名")) { name = item.name; rename = item }.tint(.blue)
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView(L10n.ui("暂无线路"), systemImage: "map", description: Text(L10n.ui("可在「我的」导入或从最近徒步生成。")))
                } else if !items.contains(where: { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
    }

    private var gallery: some View {
        HikingLibraryGallery(index: index, search: $search, query: $query, message: message,
            loading: input != nil, cancel: { input = nil; openEntry = nil; referenceID = nil },
            makePrivate: { withdrawing = $0 }, edit: { editingRoute = $0 }, open: { focused = $0 },
            use: { load($0, reference: true) },
            star: { item in perform { try files.toggleStar(item) } },
            rename: { name = $0.name; rename = $0 }, remove: { removing = $0 }, files: files, showMap: $showMap)
        .refreshable { await refreshRoutes() }
        .navigationDestination(isPresented: Binding(get: { focused != nil }, set: { if !$0 { focused = nil } })) {
            if let focused { detail(focused) }
        }
        .navigationDestination(isPresented: $showMap) {
            let routes = query.results(index.routes, search: search).filter { $0.summary?.samples.isEmpty == false }
            HikingLibraryMap(items: routes, index: index) { item in detail(item) }
        }
        .navigationDestination(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil; reload() } })) {
            if let selection {
                HikingGPXPreview(session: session, source: selection, files: files,
                                 existing: items.first { $0.digest == selection.entry.digest }, onOpenRecording: onOpenRecording)
            }
        }
    }

    var body: some View {
        Group {
            if embedded {
                embeddedList(search: embeddedSearch)
            } else {
                VStack(spacing: 0) {
                    Picker(L10n.ui("内容"), selection: $activities) {
                        Text(L10n.ui("路线")).tag(false)
                        Text(L10n.ui("活动")).tag(true)
                    }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                    if activities { activityList } else { gallery }
                }
                .navigationTitle(L10n.ui("我的"))
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $search, prompt: activities ? L10n.ui("搜索活动") : L10n.ui("搜索路线"))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !undoBatch.isEmpty && !importing { importUndoBar }
        }
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .primaryAction) {
                    Button(L10n.ui("导入"), systemImage: "plus") { importing = true }
                }
                if items.contains(where: { $0.sourceActivityID == nil && $0.workoutID == nil }) {
                    ToolbarItem(placement: .secondaryAction) {
                        Button(L10n.ui("补记徒步")) { converting = true }
                    }
                }
            }
            if !embedded, let api, pending || queue.intents.values.contains(where: { $0.account == api.accountID }) {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { HikingPublicationLibrary(api: api, session: session) } label: {
                        Label(L10n.ui("待处理"), systemImage: "clock.badge.exclamationmark")
                    }
                }
            }
        }
        .sheet(isPresented: $converting) {
            HistoryConversion(session: session, files: files, entries: items.filter { $0.workoutID == nil }).id(files.folder)
        }
        .sheet(item: $editingRoute, onDismiss: { Task { await refreshRoutes() } }) { route in
            NavigationStack { OwnedRouteEditor(route: route, session: session) }
        }
        .confirmationDialog(L10n.ui("将线路设为私密？"), isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }),
                            titleVisibility: .visible, presenting: withdrawing) { value in
            Button(L10n.ui("设为私密")) {
                Task {
                    do {
                        guard let api, api.accountID != nil else { throw DestinationAPIError.signIn }
                        try await api.withdrawPublishedRoute(value.published, key: UUID())
                        await refreshRoutes()
                    } catch { feedback.error(error.localizedDescription, title: L10n.ui("线路处理失败"), source: "recording.library") }
                }
            }
        } message: { _ in Text(L10n.ui("停止公开展示和新的下载。已下载的副本、原活动和私密原件仍保留。")) }
        .sheet(isPresented: $importing, onDismiss: {
            openedInitial = true
            reload()
            if let item = importedDetail, items.contains(where: { $0.id == item.id }) {
                load(item)
            }
            importedDetail = nil
            if openReference {
                openReference = false
                onOpenRecording()
            }
        }) {
            HikingImportFlow(files: files, initialURL: openedInitial ? nil : initialURL,
                             openDetail: { importedDetail = $0 },
                             setReference: { reference in
                try session.selectGPXReference(reference)
                openReference = true
            }) { saved in
                if !saved.isEmpty {
                    activities = saved.allSatisfy { $0.workoutID != nil }
                    let message = L10n.ui("已导入 {1} 项", "\(saved.count)")
                    let undoable = saved.filter { $0.workoutID != nil }
                    if undoable.isEmpty {
                        feedback.success(message, source: "recording.import")
                    } else {
                        noticeID = UUID()
                        undoFolder = files.folder
                        undoBatch.append(contentsOf: undoable)
                        importedNotice = message
                    }
                }
                search = ""
                query = HikingLibraryQuery()
                reload()
            }.id(files.folder)
        }
        .onChange(of: publisher.states) { _, states in
            reload()
            if states.contains(where: { $0.key.owner == api?.accountID && $0.value == .published }) {
                Task { await refreshRoutes() }
            }
        }
        .onChange(of: files.folder) { _, _ in
            openedInitial = true
            converting = false
            focused = nil
            showMap = false
            items = []
            index = HikingLibraryIndex(local: [], remote: [], owner: nil, verified: false)
            remote = []
            verified = false
            pending = false
            editingRoute = nil
            withdrawing = nil
            importing = false
            search = ""
        }
        .task(id: files.folder) {
            selection = nil
            activities = false
            undoBatch = []
            importedNotice = nil
            referenceID = nil
            input = nil
            openEntry = nil
            rename = nil
            removing = nil
            await refreshLocal()
            guard !Task.isCancelled else { return }
            if let api, let owner = api.accountID {
                for item in items {
                    let key = QuickRoutePublisher.Key(owner: owner, id: item.id)
                    if publisher.states[key] == nil, (try? key.files.read()?.quickKey) != nil {
                        publisher.resume(key, api: api)
                    }
                }
            }
            if !openedInitial, initialURL != nil || startImport { importing = true }
            if !embedded {
                await refreshRoutes()
                if let api, let cloud, !Task.isCancelled {
                    await queue.restore(api: api, cloud: cloud, session: session)
                }
            }
        }
        .task(id: input) {
            guard let url = input else { return }
            let folder = files.folder
            defer { if input == url { input = nil; openEntry = nil } }
            do {
                let source = try await HikingGPXFiles.open(url, entry: openEntry)
                guard !Task.isCancelled, folder == files.folder else { return }
                if referenceID == source.id {
                    let normalized = try await source.document.normalized(system: source.entry.system,
                                                                          routesOnly: source.document.tracks.isEmpty)
                    guard !Task.isCancelled, folder == files.folder else { return }
                    try session.selectGPXReference(normalized.reference(name: source.entry.name, libraryID: source.id))
                    onOpenRecording()
                } else if let openPreview {
                    openPreview(HikingLibraryPreview(source: source, files: files))
                } else {
                    selection = source
                }
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, title: L10n.ui("线路处理失败"), source: "recording.library") } }
        }
        .alert(L10n.ui("重命名"), isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
            TextField(L10n.ui("名称"), text: $name)
            Button(L10n.ui("确定")) { perform { try files.rename(item, to: name) } }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .confirmationDialog(L10n.ui("删除本机原件？不会撤回公开版本或删除原活动。"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button(L10n.ui("删除文件"), role: .destructive) { perform { try files.remove(item) } }
        }
    }

    private func detail(_ item: HikingGPXFiles.Entry) -> some View {
        HikingLibraryRouteDetail(item: item, files: files, session: session, onOpenRecording: onOpenRecording,
                               owned: index.owned[item.id], local: index.localIDs.contains(item.id))
    }

    private func refreshRoutes() async {
        let token = UUID()
        request = token
        guard let api, let account = api.accountID else {
            remote = []
            verified = true
            message = nil
            reload()
            return
        }
        do {
            var results: [HikingOwnedRoute] = []
            var cursor: String?
            var seen = Set<String>()
            repeat {
                let page = try await api.ownedRoutes(cursor: cursor)
                try Task.checkCancellation()
                results += page.items
                cursor = page.nextCursor
                if let cursor, !seen.insert(cursor).inserted { throw HikingGPXDocument.SourceError.invalid }
            } while cursor != nil
            guard token == request, account == self.api?.accountID else { return }
            remote = results
            verified = true
            message = nil
            reload()
            let previews = try? await api.savedPublicationPreviews()
            guard !Task.isCancelled, token == request, account == self.api?.accountID else { return }
            let recovery = HikingRoutePublicationFiles(accountID: account, activityID: nil, isRecoveredPublication: true)
            pending = previews?.items.isEmpty == false || (try? recovery.read()?.submission) != nil
        } catch {
            guard !Task.isCancelled, token == request, account == self.api?.accountID else { return }
            verified = false
            message = L10n.ui("暂时无法核实公开状态，下拉重试。")
            reload()
        }
    }

    private func refreshLocal() async {
        let library = files
        do {
            let updated = try await library.refreshedEntries()
            guard !Task.isCancelled, library.folder == files.folder else { return }
            showLocal(updated)
        } catch {
            guard !Task.isCancelled, library.folder == files.folder else { return }
            reload()
        }
    }

    private func showLocal(_ entries: [HikingGPXFiles.Entry]) {
        items = HikingLibraryIndex.applyingActivityTotals(entries, records: session.records)
        index = HikingLibraryIndex(local: items, remote: remote, owner: api?.accountID, verified: verified)
    }

    private func reload() { perform {} }
    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            showLocal(try files.list())
        } catch { feedback.error(error.localizedDescription, title: L10n.ui("线路处理失败"), source: "recording.library") }
    }
}

private struct HikingLibraryRouteDetail: View {
    let item: HikingGPXFiles.Entry
    let files: HikingGPXFiles
    let session: HikingRecordingSession
    let onOpenRecording: () -> Void
    var owned: HikingOwnedRoute?
    var local = true
    @Environment(\.destinationAPI) private var api
    @State private var resolved: HikingPublishedRoute?
    @State private var source: HikingGPXFiles.Source?
    @State private var error: String?

    var body: some View {
        Group {
            if let source {
                HikingGPXPreview(session: session, source: source, files: files, existing: item, onOpenRecording: onOpenRecording, owned: owned, remoteVersion: resolved)
            } else if let error {
                ContentUnavailableView(L10n.ui("无法读取线路"), systemImage: "map", description: Text(error))
            } else {
                ProgressView(L10n.ui("解析轨迹…"))
            }
        }.task(id: item.id) {
            guard source == nil else { return }
            do {
                if local {
                    source = try await HikingGPXFiles.open(files.original(item), entry: item)
                } else if let owned {
                    var route = owned.route
                    if owned.status == "published", let api,
                       let full = try? await api.routeVersion(route.versionId), full.id == route.id {
                        route = full
                    }
                    try Task.checkCancellation()
                    let tracks = (route.geometry?.lines ?? []).map { line in
                        HikingGPXSegment(points: line.map { HikingGPXPoint(lat: $0.latitude, lon: $0.longitude) })
                    }
                    let markers = (route.waypoints ?? []).compactMap { point in
                        point.location.map { HikingGPXPoint(lat: $0.latitude, lon: $0.longitude, name: point.name) }
                    }
                    resolved = route
                    source = .init(entry: item, bytes: Data(), document: .init(tracks: tracks, markers: markers))
                } else { throw HikingGPXDocument.SourceError.unavailable }
            }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct HikingGPXPreview: View {
    @ObservedObject var session: HikingRecordingSession
    let source: HikingGPXFiles.Source
    let files: HikingGPXFiles
    let existing: HikingGPXFiles.Entry?
    let onOpenRecording: () -> Void
    var owned: HikingOwnedRoute?
    var remoteVersion: HikingPublishedRoute?
    @State private var saved: HikingGPXFiles.Entry?
    @State private var normalized: HikingGPXDocument?
    @State private var routesOnly = false
    @State private var chosenSegment: Int?
    @State private var system: CoordinateSystem = .wgs84
    @Environment(\.appFeedback) private var feedback
    @State private var preparationError: String?
    @State private var confirm = false
    @State private var markers: [HikingWaypoint] = []
    @State private var lines: [[CLLocationCoordinate2D]] = []
    @State private var selected: HikingWaypoint?
    @State private var summary: ImportSummary?

    private var current: HikingGPXFiles.Entry? { saved ?? existing }
    private var sourceSegments: [HikingGPXSegment] { routesOnly ? source.document.routes : source.document.tracks }
    private var key: String { "\(system.rawValue)-\(routesOnly)-\(chosenSegment ?? -1)" }

    @State private var fullMap = false
    @State private var supplement = false
    private func follow() {
        guard let normalized else { return }
        do {
            if let remoteVersion, owned?.status == "published" {
                guard session.selectPublishedReference(remoteVersion) else { throw HikingGPXDocument.SourceError.unavailable }
            } else {
                try session.selectGPXReference(normalized.reference(name: source.entry.name, libraryID: source.id))
            }
            onOpenRecording()
        } catch { feedback.error(error.localizedDescription, title: L10n.ui("无法处理轨迹"), source: "recording.track") }
    }

    @concurrent private static func geometrySummary(_ doc: HikingGPXDocument) async -> ImportSummary {
        ImportSummary(doc, origin: "GPX")
    }

    private func metric(_ value: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.headline).minimumScaleFactor(0.72)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        List {
            if normalized != nil, let summary {
                Section {
                    HikingSavedRouteMap(segments: lines, waypoints: markers, interactive: false,
                                        onSelect: { _ in }, onCluster: { _ in }, markerClearance: 48)
                        .id(key).frame(height: 285).listRowInsets(EdgeInsets())
                        .overlay {
                            Button { fullMap = true } label: { Color.clear.contentShape(Rectangle()) }
                                .buttonStyle(.plain).accessibilityLabel(L10n.ui("展开地图"))
                        }
                    VStack(alignment: .leading, spacing: 12) {
                        Text(source.entry.name).font(.title2.bold())
                        if let location = owned?.route.destinationName {
                            Text(location).font(.footnote).foregroundStyle(.secondary)
                        }
                        Divider()
                        HStack {
                            metric(summary.km, L10n.ui("距离"))
                            Divider()
                            metric(summary.ascent == nil ? "—" : summary.climb, L10n.ui("累计爬升"))
                            Divider()
                            metric("\(lines.count)", L10n.ui("分段"))
                        }
                        HikingTrackQualityNotice(gaps: summary.gapCount ?? 0, health: source.entry.workoutID != nil)
                        if let duration = summary.workoutDuration, duration.isFinite, duration > 0 {
                            LabeledContent(L10n.ui("训练时间"), value: Duration.seconds(duration).formatted(.time(pattern: .hourMinuteSecond)))
                                .font(.subheadline)
                        }
                    }.padding(.vertical, 6)
                }
            }
            if let current {
                LibraryPublicationActions(item: current, session: session, files: files, openRecording: onOpenRecording, initial: owned)
            }
            if remoteVersion == nil && (current == nil || sourceSegments.count > 1 || (!source.document.routes.isEmpty && !source.document.tracks.isEmpty)) {
            Section {
                Picker(L10n.ui("原始坐标系"), selection: $system) {
                    Text("WGS84").tag(CoordinateSystem.wgs84)
                    Text("GCJ-02").tag(CoordinateSystem.gcj02)
                }.disabled(current != nil)
                if !source.document.routes.isEmpty && !source.document.tracks.isEmpty {
                    Picker(L10n.ui("文件内容"), selection: $routesOnly) {
                        Text(L10n.ui("轨迹")).tag(false)
                        Text(L10n.ui("路线")).tag(true)
                    }
                }
                if sourceSegments.count > 1 {
                    Picker(L10n.ui("使用分段"), selection: $chosenSegment) {
                        Text(L10n.ui("全部分段")).tag(nil as Int?)
                        ForEach(sourceSegments.indices, id: \.self) { index in
                            let item = sourceSegments[index]
                            Text(L10n.ui("{1} · {2} · {3} 点", "\(index + 1)", "\(item.name)", "\(item.points.count)")).tag(Optional(index))
                        }
                    }
                }
                if current == nil {
                    Button(L10n.ui("保存原件到本机")) {
                        do { saved = try files.save(source, system: system) }
                        catch { feedback.error(error.localizedDescription, title: L10n.ui("无法处理轨迹"), source: "recording.track") }
                    }
                }
            }
            }
            if let normalized {
                Section(L10n.ui("轨迹信息")) {
                    LabeledContent(L10n.ui("定位点"), value: String(lines.reduce(0) { $0 + $1.count }))
                    if let start = normalized.tracks.first?.points.first?.date { LabeledContent(L10n.ui("首点时间"), value: start.formatted()) }
                    if let end = normalized.tracks.last?.points.last?.date { LabeledContent(L10n.ui("末点时间"), value: end.formatted()) }
                    if normalized.warnings > 0 { Text(L10n.ui("已忽略 {1} 个无效时间、速度、海拔或精度值。", "\(normalized.warnings)")) }
                }
                Section {
                    NavigationLink(L10n.ui("导出标准 GPX")) { HikingGPXExport(name: source.entry.name, document: normalized) }
                    if lines.contains(where: { $0.count > 1 }) {
                        Button(L10n.ui("从这条轨迹继续记录")) { confirm = true }.disabled(session.canResume)
                    }
                }
                HikingGPXMarkerList(markers: markers)
            } else if let preparationError {
                ContentUnavailableView(L10n.ui("无法处理轨迹"), systemImage: "map", description: Text(preparationError))
            } else {
                ProgressView(L10n.ui("正在准备轨迹…"))
            }
        }
        .navigationTitle(L10n.ui("线路详情")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let current, remoteVersion == nil {
                if current.workoutID == nil && current.sourceActivityID == nil {
                    ToolbarItem(placement: .secondaryAction) {
                        Button(L10n.ui("补记徒步"), systemImage: "figure.hiking") { supplement = true }
                    }
                }
                ToolbarItem { ShareLink(item: files.original(current)) { Label(L10n.ui("分享 GPX 原件"), systemImage: "square.and.arrow.up") } }
            }
        }
        .sheet(isPresented: $supplement) {
            if let current { HistoryConversion(session: session, files: files, entries: [current]) }
        }
        .safeAreaInset(edge: .bottom) {
            if normalized != nil {
                HStack {
                    Button(action: follow) {
                        Label(source.entry.workoutID == nil ? L10n.ui("沿此路线走") : L10n.ui("再走一次"), systemImage: "location.north.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.glassProminent).tint(Color(red: 0, green: 0.4, blue: 0.27))
                        .disabled(!lines.contains { $0.count > 1 })
                    Button(L10n.ui("地图"), systemImage: "map") { fullMap = true }.buttonStyle(.glass)
                }.controlSize(.large).padding(.horizontal).padding(.vertical, 8)
            }
        }
        .navigationDestination(isPresented: $fullMap) {
            HikingSavedRouteMap(segments: lines, waypoints: markers, interactive: true,
                                onSelect: { selected = $0 }, onCluster: { selected = $0.first })
                .ignoresSafeArea()
                .sheet(item: $selected) { point in
                    HikingGPXMarkerDetail(point: point).padding().presentationDetents([.medium, .large])
                }
        }
        .onAppear {
            system = current?.system ?? system
            if source.document.tracks.isEmpty { routesOnly = true }
        }
        .onChange(of: routesOnly) { _, _ in chosenSegment = nil }
        .task(id: key) {
            preparationError = nil
            normalized = nil
            do {
                var input = source.document
                if let chosenSegment, sourceSegments.indices.contains(chosenSegment) {
                    if routesOnly { input.routes = [sourceSegments[chosenSegment]] }
                    else {
                        var selected = sourceSegments[chosenSegment]
                        selected.startsAfterGap = false
                        input.tracks = [selected]
                    }
                }
                let data = try await input.normalized(system: system, routesOnly: routesOnly)
                guard !Task.isCancelled else { return }
                let geometry = await Self.geometrySummary(data)
                guard !Task.isCancelled else { return }
                markers = data.markers.enumerated().map { $0.element.waypoint(index: $0.offset) }
                lines = data.tracks.map { $0.points.map(\.coordinate) }
                if let remoteVersion {
                    var totals = geometry
                    totals.distance = remoteVersion.distanceM
                    totals.ascent = remoteVersion.ascentM ?? geometry.ascent
                    summary = totals
                } else {
                    let entry = current ?? source.entry
                    let resolved = HikingLibraryIndex.applyingActivityTotals([entry], records: session.records)
                    summary = HikingLibraryIndex.displaySummary(entry: resolved.first ?? entry, geometry: geometry,
                                                                wholeTrack: !routesOnly && chosenSegment == nil)
                }
                normalized = data
            } catch { if !Task.isCancelled { preparationError = error.localizedDescription } }
        }
        .confirmationDialog(L10n.ui("创建续录副本？"), isPresented: $confirm, titleVisibility: .visible) {
            Button(L10n.ui("创建并进入录制")) {
                do {
                    guard let store = session.store, let normalized, !session.canResume else {
                        throw HikingGPXDocument.SourceError.unavailable
                    }
                    let header = try store.createGPXContinuation(normalized)
                    try session.continueFromGPX(header)
                    onOpenRecording()
                } catch { feedback.error(error.localizedDescription, title: L10n.ui("无法处理轨迹"), source: "recording.track") }
            }
        } message: {
            Text(L10n.ui("保留历史路径和航点，从新段开始计时与计算里程。开启自动同步时，保存活动后也会同步这些历史数据。"))
        }
    }
}

struct HikingGPXMarkerList: View {
    let markers: [HikingWaypoint]
    var body: some View {
        if !markers.isEmpty {
            DisclosureGroup(L10n.ui("原始航点 · {1}", "\(markers.count)")) {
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

struct ActivityRouteBuilder: View {
    let session: HikingRecordingSession
    let record: HikingSavedRecord
    let openRecording: () -> Void
    @Environment(\.destinationAPI) private var api
    @State private var name = ""
    @State private var entry: HikingGPXFiles.Entry?
    @State private var saving = false
    @State private var error: String?
    private var files: HikingGPXFiles { .library(owner: api?.accountID) }

    var body: some View {
        Group {
            if let entry {
                HikingLibraryRouteDetail(item: entry, files: files, session: session, onOpenRecording: openRecording)
            } else {
                Form {
                    Section(L10n.ui("线路名称")) { TextField(L10n.ui("输入线路名称"), text: $name) }
                    Section {
                        LabeledContent(L10n.ui("原活动"), value: L10n.ui(record.activity))
                        LabeledContent(L10n.ui("日期"), value: record.startedAt.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent(L10n.ui("距离"), value: String(format: "%.2f km", record.distanceMeters / 1000))
                    } footer: {
                        Text(L10n.ui("只保存轨迹和海拔到本机，不含时间、速度、照片、标记或笔记。删除原活动不会删除这条线路。"))
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                    Button(saving ? L10n.ui("正在生成…") : L10n.ui("保存到我的线路")) { saving = true }
                        .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.navigationTitle(L10n.ui("生成线路")).navigationBarTitleDisplayMode(.inline)
            }
        }
        .task(id: files.folder) {
            entry = nil
            name = L10n.ui(record.activity) + " " + record.startedAt.formatted(date: .numeric, time: .omitted)
            do { entry = try files.list().first { $0.sourceActivityID == record.id } }
            catch { self.error = error.localizedDescription }
        }
        .task(id: saving) {
            guard saving else { return }
            defer { saving = false }
            let library = files
            do {
                guard let doc = try session.store?.gpxDocument(for: record) else { throw HikingGPXDocument.SourceError.unavailable }
                let source = try await HikingGPXFiles.activitySource(doc, name: name, id: record.id, record: record)
                try Task.checkCancellation()
                guard library.folder == files.folder, session.records.contains(where: { $0.id == record.id }) else { return }
                entry = try library.save(source, system: .wgs84)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

/// Enter the same owner detail from a completed hike, including when no GPX has been saved.
struct ActivityOwnedRouteDetail: View {
    let owner: Int64?
    let route: HikingOwnedRoute
    let session: HikingRecordingSession
    let onOpenRecording: () -> Void
    @State private var index: HikingLibraryIndex?

    var body: some View {
        Group {
            if let index, let entry = index.entries.first(where: { index.owned[$0.id]?.id == route.id }) {
                HikingLibraryRouteDetail(item: entry, files: .library(owner: owner), session: session,
                                         onOpenRecording: onOpenRecording, owned: route,
                                         local: index.localIDs.contains(entry.id))
            } else if index == nil {
                ProgressView(L10n.ui("正在读取线路…"))
            } else {
                ContentUnavailableView(L10n.ui("暂时无法读取线路"), systemImage: "map")
            }
        }.task(id: route.id) {
            let entries = (try? await HikingGPXFiles.library(owner: owner).refreshedEntries()) ?? []
            let local = HikingLibraryIndex.applyingActivityTotals(entries, records: session.records)
            index = HikingLibraryIndex(local: local, remote: [route], owner: owner, verified: true)
        }
    }
}
