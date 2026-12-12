import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

struct HikingRoutePublicationView: View {
    enum Source {
        case activity(HikingSavedRecord, HikingRecordingSession, HikingActivityDestination?)
        case gpx

        var record: HikingSavedRecord? {
            if case .activity(let record, _, _) = self { return record }
            return nil
        }
    }

    let initialSource: Source
    @Environment(\.destinationAPI) private var api
    @State private var draft = HikingRoutePublicationDraft()
    @State private var loadedAccount: Int64?
    @State private var activity: HikingCloudActivityRevision?
    @State private var sourceLines: [[CLLocationCoordinate2D]] = []
    @State private var sourceMarkers: [HikingWaypoint] = []
    @State private var mapID = UUID()
    @State private var isLoadingSource = false
    @State private var importing = false
    @State private var choosingDestination = false
    @State private var preview: HikingRoutePublicationPreview?
    @State private var publishedDetails: HikingPublishedRoute?
    @State private var reviewing = false
    @State private var editing = false
    @State private var sending = false
    @State private var confirmWithdraw = false
    @State private var confirmNew = false
    @State private var sourceError: String?
    @State private var actionError: String?
    @State private var draftError: String?

    var body: some View {
        Group {
            if api?.accountID == nil {
                ContentUnavailableView("登录后发布线路", systemImage: "person.crop.circle",
                                       description: Text("请在设置中登录账号，再打开此页面。"))
            } else if loadedAccount == nil || loadedAccount != api?.accountID {
                ProgressView("正在读取线路草稿…")
            } else {
                editor
            }
        }
        .navigationTitle(draft.published == nil ? "创建公开线路" : "我的公开线路")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: api?.accountID) { await load() }
        .onChange(of: draft.input) { _, _ in
            if let files {
                do { try files.write(draft); draftError = nil }
                catch { draftError = "草稿暂时无法保存在本机。\(error.localizedDescription)" }
            }
        }
        .sheet(isPresented: $choosingDestination) {
            if let api {
                HikingPublicationDestinationPicker(api: api, selectedID: draft.input.destinationId) { place in
                    draft.input.destinationId = place.id
                    draft.input.destinationName = place.name
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml]) { result in
            Task { await importFile(result) }
        }
        .navigationDestination(isPresented: $reviewing) {
            if let preview {
                HikingRoutePublicationReview(
                    preview: preview, destinationName: draft.input.destinationName,
                    photos: photoChoices, sending: sending,
                    hasSubmitted: draft.submission != nil, error: actionError,
                    publish: { Task { await submit(preview.id) } }
                )
            }
        }
        .confirmationDialog("下架这条线路？", isPresented: $confirmWithdraw, titleVisibility: .visible) {
            Button("确认下架", role: .destructive) { Task { await withdraw() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("下架后将停止公开展示和新的离线下载。")
        }
        .confirmationDialog("开始创建另一条线路？", isPresented: $confirmNew, titleVisibility: .visible) {
            Button("开始新草稿") { startNewDraft() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("新的草稿将使用另一份 GPX。此线路仍可在「我的发布与预览」管理。")
        }
    }

    private var files: HikingRoutePublicationFiles? {
        guard let loadedAccount, loadedAccount == api?.accountID else { return nil }
        if let record = initialSource.record {
            guard let id = UUID(uuidString: record.id) else { return nil }
            return .init(accountID: loadedAccount, activityID: id)
        }
        return .init(accountID: loadedAccount, activityID: nil)
    }

    private var editor: some View {
        Form {
            if let published = draft.published, !editing, draft.submission == nil {
                publishedSection(published)
            } else if draft.submission != nil {
                Section("发布状态") {
                    Label("等待确认发布结果", systemImage: "clock.arrow.circlepath")
                    Text("恢复网络后可以查询本次提交结果。")
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await submit(nil) }
                    } label: {
                        if sending { ProgressView("正在确认…") } else { Text("重新确认发布结果") }
                    }
                    .disabled(sending)
                }
            } else {
                sourceSection
                routeDetails
                if let activity {
                    HikingPublicationSelection(
                        activity: activity,
                        photoChoices: photoChoices,
                        waypointIDs: $draft.input.waypointIDs,
                        attachmentIDs: $draft.input.attachmentIDs
                    )
                    .disabled(sending)
                }
                Section {
                    Button {
                        Task { await requestPreview() }
                    } label: {
                        if sending { ProgressView("正在生成预览…") } else {
                            Label("预览公开内容", systemImage: "eye")
                        }
                    }
                    .accessibilityIdentifier("hiking.publication.preview")
                    .disabled(!validInput || sending || isLoadingSource)
                } footer: {
                    Text("公开版可包含裁剪后的线路、你选中的标记及照片。每项内容会在发布前列出供你确认。")
                }
            }
            if let api {
                Section {
                    NavigationLink("我的发布与预览") { HikingPublicationLibrary(api: api) }
                }
            }
            if let actionError { Text(actionError).foregroundStyle(.red) }
            if let draftError { Text(draftError).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var sourceSection: some View {
        Section {
            switch initialSource {
            case .activity(let record, _, _):
                LabeledContent("轨迹来源", value: record.startedAt.formatted(date: .abbreviated, time: .shortened))
                if let activity {
                    LabeledContent("活动版本", value: "第 \(activity.serverRevision) 版")
                } else {
                    HikingActivityFileBackup(record: record)
                }
                Button("读取最新云端版本", systemImage: "arrow.clockwise") {
                    Task { await loadActivity() }
                }
                .disabled(isLoadingSource || sending)
            case .gpx:
                Button("选择 GPX 文件", systemImage: "doc.badge.plus") { importing = true }
                    .disabled(isLoadingSource || sending)
                if let name = draft.input.gpxName {
                    Text(name).foregroundStyle(.secondary)
                    Toggle("公开 GPX 航点", isOn: Binding(
                        get: { draft.input.includeGPXWaypoints ?? true },
                        set: { draft.input.includeGPXWaypoints = $0 }
                    ))
                    .disabled(sending)
                }
            }
            if case .gpx = initialSource, !sourceMarkers.isEmpty {
                HikingGPXMarkerList(markers: sourceMarkers)
                let count = (draft.input.includeGPXWaypoints ?? true) ? sourceMarkers.count : 0
                LabeledContent("裁剪前拟公开航点", value: "\(count)")
                if count > 100 {
                    Text("超过 100 个公开航点，请关闭公开航点或精简文件。").foregroundStyle(.red)
                }
            }
            if isLoadingSource { ProgressView("正在读取轨迹…") }
            if let sourceError { Text(sourceError).foregroundStyle(.secondary) }
            if sourceLines.contains(where: { $0.count > 1 }) {
                HikingSavedRouteMap(segments: sourceLines, waypoints: sourceMarkers, interactive: false,
                                    onSelect: { _ in }, onCluster: { _ in })
                    .id(mapID)
                    .frame(height: 175)
                    .accessibilityLabel("原始轨迹，共 \(sourceLines.count) 段")
            }
        } header: {
            Text("轨迹来源")
        } footer: {
            switch initialSource {
            case .activity: Text("使用当前账号已同步的活动版本。")
            case .gpx: Text("支持 UTF-8 GPX，最多 2 MB、12,000 个轨迹点及 100 个公开航点。请在发布前核对航点的位置与说明。")
            }
        }
    }

    private var routeDetails: some View {
        Group {
            Section("线路资料") {
                Button { choosingDestination = true } label: {
                    HStack {
                        Text("所属目的地").foregroundStyle(.primary)
                        Spacer()
                        Text(draft.input.destinationName ?? "请选择").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .disabled(draft.published != nil)
                TextField("线路名称", text: $draft.input.title)
                TextField("线路说明（可选）", text: $draft.input.description, axis: .vertical)
                    .lineLimit(2...5)
                Picker("难度", selection: $draft.input.difficulty) {
                    ForEach(HikingRouteDifficulty.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("走法", selection: $draft.input.routeType) {
                    Text("往返").tag("out_and_back")
                    Text("环线").tag("loop")
                    Text("穿越").tag("point_to_point")
                }
                Picker("完整度", selection: $draft.input.coverage) {
                    Text("部分线路").tag("partial")
                    Text("完整线路").tag("complete")
                }
                TextField("预计分钟数（可选）", value: $draft.input.estimatedDurationMinutes, format: .number)
                    .keyboardType(.numberPad)
            }
            Section {
                TextField("从起点移除的米数", value: $draft.input.trimStartM, format: .number)
                    .keyboardType(.numberPad).accessibilityLabel("从起点移除的米数")
                TextField("从终点移除的米数", value: $draft.input.trimEndM, format: .number)
                    .keyboardType(.numberPad).accessibilityLabel("从终点移除的米数")
            } header: {
                Text("裁剪首尾")
            } footer: {
                Text("可去掉住宅、停车位置等敏感的首尾路段。留空表示保留，实际边界以预览地图为准。")
            }
        }
        .disabled(sending)
    }

    private func publishedSection(_ route: HikingRoutePublicationDraft.Published) -> some View {
        Section("发布状态") {
            Label(route.withdrawn ? "线路已下架" : "线路已公开", systemImage: route.withdrawn ? "eye.slash" : "checkmark.circle")
                .foregroundStyle(route.withdrawn ? Color.secondary : Color.green)
            LabeledContent("线路版本", value: "第 \(route.versionNo) 版")
            if !route.withdrawn {
                if let api, let publishedDetails {
                    NavigationLink("查看公开线路") {
                        HikingPublishedRouteView(api: api, initial: publishedDetails)
                    }
                }
                Button("编辑并发布新版") { editing = true }
                Button("下架线路", role: .destructive) { confirmWithdraw = true }
                    .disabled(sending)
            }
            if case .gpx = initialSource {
                Button("从另一份 GPX 创建线路") { confirmNew = true }
            }
        }
    }

    private var validInput: Bool {
        let input = draft.input
        let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimStart = input.trimStartM ?? 0
        let trimEnd = input.trimEndM ?? 0
        let minutesOK = input.estimatedDurationMinutes.map { (1...10_080).contains($0) } ?? true
        guard (1...120).contains(title.count), input.description.count <= 4_000,
              input.destinationId != nil, minutesOK,
              (0...1_000_000).contains(trimStart), (0...1_000_000).contains(trimEnd)
        else { return false }
        switch initialSource {
        case .activity: return activity != nil
        case .gpx:
            return input.gpx != nil && sourceLines.contains { $0.count >= 2 } &&
                (input.includeGPXWaypoints == false || sourceMarkers.count <= 100)
        }
    }

    private func load() async {
        guard let api, let account = api.accountID else {
            loadedAccount = nil
            draft = .init()
            activity = nil
            sourceLines = []
            sourceMarkers = []
            preview = nil
            reviewing = false
            return
        }
        guard loadedAccount != account else { return }
        loadedAccount = account
        draft = .init()
        activity = nil
        sourceLines = []
        sourceMarkers = []
        preview = nil
        publishedDetails = nil
        sourceError = nil
        actionError = nil
        draftError = nil
        editing = false
        reviewing = false
        do {
            if let saved = try files?.read() {
                draft = saved
            } else if case .activity(let record, _, let destination) = initialSource {
                draft.input.title = "\(record.activity) · \(record.startedAt.formatted(date: .abbreviated, time: .omitted))"
                draft.input.destinationId = destination?.id
                draft.input.destinationName = destination?.name
            }
        } catch {
            draftError = "无法读取本机草稿。\(error.localizedDescription)"
        }
        if case .activity(let record, let recording, _) = initialSource {
            sourceLines = recording.segments(for: record)
            mapID = UUID()
            await loadActivity()
        } else if let gpx = draft.input.gpx {
            do {
                let source = try await HikingPublicationGPX.restore(gpx)
                guard active(account) else { return }
                showSource(source)
            } catch { if active(account) { sourceError = error.localizedDescription } }
        }
        if let route = draft.published, !route.withdrawn {
            let details = try? await api.routeVersion(route.versionID)
            if active(account) { publishedDetails = details }
        }
    }

    private func loadActivity() async {
        guard let api, let account = api.accountID, let record = initialSource.record,
              let id = UUID(uuidString: record.id), !isLoadingSource else { return }
        isLoadingSource = true
        defer { isLoadingSource = false }
        do {
            let source = try await api.publicationActivity(id)
            guard active(account) else { return }
            guard source.status == "finished", source.trackFileID != nil else {
                activity = nil
                sourceError = "这次活动还没有可发布的已同步轨迹。"
                return
            }
            activity = source
            sourceError = nil
            let missingPoints = draft.input.waypointIDs.subtracting(source.waypoints.map(\.id))
            let missingPhotos = draft.input.attachmentIDs.subtracting(source.attachments.map(\.id))
            if !missingPoints.isEmpty || !missingPhotos.isEmpty {
                draft.input.waypointIDs.subtract(missingPoints)
                draft.input.attachmentIDs.subtract(missingPhotos)
                sourceError = "云端版本有更新，请重新核对要公开的标记和照片。"
            }
        } catch let failure as HikingActivitySyncAPIError where failure.status == 404 {
            guard active(account) else { return }
            activity = nil
            sourceError = "请先私密同步这次活动，再读取云端版本。"
        } catch {
            if active(account) { sourceError = error.localizedDescription }
        }
    }

    private func importFile(_ result: Result<URL, Error>) async {
        guard let account = loadedAccount, !isLoadingSource else { return }
        isLoadingSource = true
        defer { isLoadingSource = false }
        do {
            let url = try result.get()
            let source = try await HikingPublicationGPX.read(url)
            guard active(account) else { return }
            showSource(source)
            draft.input.gpx = source.text
            draft.input.gpxName = url.lastPathComponent
            if draft.input.title.isEmpty {
                draft.input.title = String(url.deletingPathExtension().lastPathComponent.prefix(120))
            }
            sourceError = nil
        } catch {
            if active(account) { sourceError = error.localizedDescription }
        }
    }

    private func showSource(_ source: HikingPublicationGPX) {
        sourceMarkers = source.markers.enumerated().map { $0.element.waypoint(index: $0.offset) }
        sourceLines = source.segments.map { $0.compactMap(HikingGeometry.coordinate) }
        mapID = UUID()
    }

    private func requestPreview() async {
        guard let api, let account = api.accountID, let destinationID = draft.input.destinationId,
              validInput, !sending else { return }
        sending = true
        actionError = nil
        defer { sending = false }
        do {
            let value = try await api.publicationPreview(input: draft.input, destinationID: destinationID,
                                                         activity: activity, published: draft.published)
            guard active(account) else { return }
            preview = value
            reviewing = true
        } catch {
            if active(account) {
                actionError = Self.publicationMessage(error)
                if case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED") = error {
                    await loadActivity()
                }
            }
        }
    }

    private func submit(_ previewID: UUID?) async {
        guard let api, let account = api.accountID, let files, !sending else { return }
        let submission: HikingRoutePublicationDraft.Submission
        if let pending = draft.submission { submission = pending }
        else if let previewID { submission = .init(previewID: previewID, key: UUID()) }
        else { return }
        var performing = draft
        performing.submission = submission
        do { try files.write(performing) } catch {
            actionError = "无法保存发布请求，请释放本机空间后重试。"
            return
        }
        draft = performing
        sending = true
        actionError = nil
        defer { sending = false }
        do {
            let response = try await api.publishRoute(submission)
            let result = HikingRoutePublicationDraft.Published(routeID: response.id, versionID: response.versionId,
                                                                versionNo: response.versionNo)
            performing.published = result
            performing.submission = nil
            try files.write(performing)
            guard active(account) else { return }
            draft = performing
            publishedDetails = response
            reviewing = false
            preview = nil
            editing = false
        } catch {
            guard active(account) else { return }
            if case DestinationAPIError.http(let status, _) = error,
               [400, 404, 409, 410, 422].contains(status) {
                performing.submission = nil
                do {
                    try files.write(performing)
                    draft = performing
                    reviewing = false
                    preview = nil
                } catch {
                    actionError = "无法更新本机草稿。请保留当前页面后重试。"
                    return
                }
            }
            actionError = Self.publicationMessage(error)
            if case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED") = error {
                await loadActivity()
            }
        }
    }

    private static func publicationMessage(_ error: Error) -> String {
        switch error {
        case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED"):
            "活动的云端版本有变化，请按最新版本重新预览。"
        case DestinationAPIError.http(409, "ROUTE_DESTINATION_CHANGED"):
            "目的地有变化，请重新选择地点并生成预览。"
        case DestinationAPIError.http(410, "ROUTE_PREVIEW_EXPIRED"):
            "预览已过期，请重新生成预览。"
        case DestinationAPIError.http(422, "TRIM_REMOVES_ROUTE"):
            "裁剪后没有剩余轨迹，请减少移除的米数。"
        case DestinationAPIError.http(422, "GPX_TOO_MANY_WAYPOINTS"):
            "一条线路最多可公开 100 个航点。请精简 GPX 文件，或关闭「公开 GPX 航点」后重新预览。"
        default: error.localizedDescription
        }
    }

    private func withdraw() async {
        guard let api, let account = api.accountID, var route = draft.published, let files, !sending else { return }
        sending = true
        actionError = nil
        defer { sending = false }
        do {
            try await api.withdrawPublishedRoute(route, key: routeWithdrawalKey)
            route.withdrawn = true
            var updated = draft
            updated.published = route
            try files.write(updated)
            guard active(account) else { return }
            draft = updated
        } catch {
            if active(account) { actionError = error.localizedDescription }
        }
    }

    @State private var routeWithdrawalKey = UUID()

    private func startNewDraft() {
        guard let files else { return }
        do {
            let newDraft = HikingRoutePublicationDraft()
            try files.write(newDraft)
            draft = newDraft
            preview = nil
            publishedDetails = nil
            sourceLines = []
            sourceMarkers = []
            routeWithdrawalKey = UUID()
            actionError = nil
            sourceError = nil
        } catch { actionError = error.localizedDescription }
    }

    private func active(_ account: Int64) -> Bool {
        !Task.isCancelled && loadedAccount == account && api?.accountID == account
    }

    private var photoChoices: [HikingPublicationPhotoChoice] {
        guard let activity, case .activity(let record, let recording, _) = initialSource else { return [] }
        let available = ["waypoint_photo", "review_photo", "activity_photo"]
        let localPoints = recording.waypoints(for: record)
        let pointTitles = Dictionary(uniqueKeysWithValues: activity.waypoints.map { ($0.id, $0.name) })
        var seenWaypointPhotos: Set<UUID> = []
        return activity.attachments.filter { available.contains($0.role) }.map { item in
            let title: String
            let url: URL?
            if let point = item.waypointID {
                title = "\(pointTitles[point] ?? "沿途标记") · 照片 \(item.sortOrder + 1)"
                let marker = localPoints.first { UUID(uuidString: $0.id) == point }
                let firstPhoto = seenWaypointPhotos.insert(point).inserted
                url = firstPhoto ? marker?.photoURL : nil
            } else {
                title = "活动相册 · 照片 \(item.sortOrder + 1)"
                url = recording.photoURL(item.id, for: record, thumbnail: true)
            }
            return .init(id: item.id, waypointID: item.waypointID, title: title,
                         localURL: url, activityID: activity.activityID,
                         revision: activity.serverRevision, fileID: item.fileID,
                         size: item.size, sha256: item.sha256)
        }
    }
}
