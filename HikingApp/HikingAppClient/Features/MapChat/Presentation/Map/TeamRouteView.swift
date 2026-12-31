import MapKit
import PhotosUI
import SwiftUI

extension TrailTeamSession.RouteUpdate {
    func present(using feedback: AppFeedback) {
        switch self {
        case .recommended: feedback.success(L10n.ui("已推荐给队友"), source: "chat.team")
        case .replaced: feedback.success(L10n.ui("队伍线路已更新"), source: "chat.team")
        case .cleared: feedback.success(L10n.ui("已取消推荐"), source: "chat.team")
        case .external: feedback.info(L10n.ui("队伍推荐线路已变更，已显示最新线路。"), source: "chat.team")
        case .externalClear: feedback.info(L10n.ui("队伍已取消线路推荐。"), source: "chat.team")
        }
    }
}

struct TeamRouteView: View {
    let session: TrailTeamSession
    let value: PlanLiveSnapshot
    let recordingMode: Bool
    let follow: (String) async throws -> Void
    let close: () -> Void

    @Environment(\.appFeedback) private var feedback
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var choice: TrailTeamRoute?
    @State private var picking = false
    @State private var busy = false
    @State private var removing = false
    @State private var problem: String?
    @State private var route: HikingPublishedRoute?
    @State private var retry = 0
    @State private var errorText: String?
    @State private var attachments: [Data] = []
    @State private var importing = false
    @State private var pickedPreview: HikingPublishedRoute?

    private var target: TrailTeamRoute? { choice ?? value.route }
    private var publishing: Bool { value.isLeader && target?.id != value.route?.id }
    private var following: Bool { recording.publishedReference?.versionId == target.map { value.teamOnly == true ? "team-" + $0.id : $0.id } && !recording.referenceReversed }

    var body: some View {
        Group {
            if value.isLeader && (target == nil || picking) {
                TeamRouteChooser(api: runtime.destinationAPI, destinationID: value.destinationId, recordingMode: recordingMode,
                                 active: value.routeVersionId, offline: session.offline, preview: { picked in
                    attachments = []
                    pickedPreview = picked
                    choice = TrailTeamRoute(id: picked.versionId, title: picked.title)
                    picking = false
                }, recommend: { picked in
                    change("publish", id: picked.versionId)
                })
                if picking { Button(L10n.ui("返回线路预览")) { picking = false }.frame(minHeight: 44) }
            } else {
                previewContent
            }
        }
        .navigationTitle(L10n.ui("队伍线路"))
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
        .onChange(of: value.routeRevision) {
            guard let update = session.externalUpdate(for: value) else { return }
            choice = nil
            pickedPreview = nil
            attachments = []
            picking = false
            removing = false
            update.present(using: feedback)
        }
        .teamProblem($problem)
    }

    private var previewContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let target {
                    Text(target.title).font(.title2.bold())
                    if let route, route.versionId == target.id {
                        routeInfo(route)
                    } else if let errorText {
                        Text(errorText).foregroundStyle(.secondary)
                        Button(L10n.ui("重新加载")) { retry += 1 }
                    } else { ProgressView(L10n.ui("正在读取线路…")) }
                } else {
                    Label(L10n.ui("队长还没有设置线路"),
                          systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.headline)
                }
                if value.isLeader { leaderOptions }
                if let target {
                    if publishing {
                        primary(pickedPreview?.teamOnly == true ? L10n.ui("仅推荐给本队") : L10n.ui("发布到队伍"), id: "team.route.publish") {
                            change("publish", id: target.id, privateSource: pickedPreview?.versionId == target.id && pickedPreview?.teamOnly == true ? pickedPreview : nil)
                        }.disabled(session.offline || importing)
                        if choice != nil {
                            Button(L10n.ui("取消选择")) { choice = nil; pickedPreview = nil; attachments = [] }.frame(maxWidth: .infinity, minHeight: 44)
                        }
                    } else if !recordingMode {
                        Text(L10n.ui("开始记录后可在地图上跟随这条线路。")).font(.footnote).foregroundStyle(.secondary)
                    } else if following && value.adoptedByMe {
                        Label(L10n.ui("正在跟随队伍线路"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(HikingDiscoveryStyle.forest)
                    } else {
                        if recording.mapReferenceID != nil && !following {
                            Text(L10n.ui("将替换当前跟线，已走轨迹会保留。")).font(.footnote).foregroundStyle(.secondary)
                        }
                        primary(following ? L10n.ui("确认采用当前线路") : L10n.ui("跟随线路"), id: "team.route.follow") {
                            change("follow", id: target.id)
                        }
                        Button(L10n.ui("暂不跟随"), action: close).frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                if value.isLeader && value.route != nil && !publishing {
                    Button(L10n.ui("取消线路推荐"), role: .destructive) { removing = true }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 20)
        }
        .task(id: "\(target?.id ?? "")-\(retry)") {
            route = nil
            errorText = nil
            guard let id = target?.id else { return }
            if let pickedPreview, pickedPreview.versionId == id { route = pickedPreview }
            if route?.teamOnly == true { return }
            let preview: HikingPublishedRoute?
            if value.teamOnly == true && value.routeVersionId == id {
                preview = try? await session.privateRoute(id, planID: value.id)
            } else {
                preview = await runtime.destinationAPI.routePreview(versionID: id)
            }
            guard !Task.isCancelled, target?.id == id else { return }
            guard let preview, preview.versionId == id else {
                if route != nil { return }
                errorText = L10n.ui("暂时无法显示预览，可重试或直接加载完整线路。")
                return
            }
            route = preview
        }
        .confirmationDialog(L10n.ui("取消推荐后，已跟随的队友仍会保留当前线路。"), isPresented: $removing, titleVisibility: .visible) {
            Button(L10n.ui("取消线路推荐"), role: .destructive) { change("clear") }
            Button(L10n.ui("返回"), role: .cancel) {}
        }
    }

    @ViewBuilder private func routeInfo(_ route: HikingPublishedRoute) -> some View {
        let summary = [publishing ? L10n.ui("待发布") : L10n.ui("队长推荐"), RecordingRouteDistance.text(route.distanceM),
                       route.ascentM.map { L10n.ui("爬升 {1} m", "\(Int($0.rounded()))") }].compactMap { $0 }
        Text(summary.joined(separator: " · ")).foregroundStyle(.secondary).font(.subheadline)
        if let geometry = route.geometry {
            TeamRouteMap(lines: HikingCoordinates.project(geometry.lines)).id(route.versionId)
                .frame(height: 158).clipShape(.rect(cornerRadius: 18))
            if recordingMode, let point = recording.reliableRecordingFix(at: Date()),
               let meters = HikingRouteProximity.meters(from: point.coordinate, to: geometry.lines) {
                Text(L10n.ui("距线路直线约 ") + RecordingRouteDistance.text(meters)).font(.footnote).foregroundStyle(.secondary)
            }
        }
        if route.teamOnly == true {
            Label(L10n.ui("仅本队可查看轨迹、标记和选中的照片，不公开发布。"), systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary)
            TeamRoutePhotos(published: route.teamPhotos ?? [], editing: publishing,
                            photos: $attachments, importing: $importing, problem: $problem)
                .id(route.versionId)
        }
        HikingRoutePublicContent(route: route, api: runtime.destinationAPI)
        if route.coverage != "complete" {
            Label(L10n.ui("仅覆盖部分路段，跟线时请留意轨迹中断处"), systemImage: "exclamationmark.triangle").font(.footnote)
        }
    }

    @ViewBuilder private var leaderOptions: some View {
        Button { picking = true } label: {
            HStack {
                Text(L10n.ui("选择其他线路"))
                Spacer()
                Image(systemName: "chevron.right").font(.footnote)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("team.route.select")
        if publishing {
            Text(L10n.ui("队友可自行决定是否跟随"))
                .font(.footnote).foregroundStyle(.secondary)
        }
        if session.offline { Text(L10n.ui("网络恢复后可发布线路")).font(.footnote).foregroundStyle(.secondary) }
    }

    private func primary(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
            .accessibilityIdentifier(id)
    }

    private func change(_ action: String, id: String? = nil, privateSource: HikingPublishedRoute? = nil) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard session.team?.id == value.id else { throw ChatFailure.stale }
                guard session.team?.routeRevision == value.routeRevision else { return }
                if action == "follow", let id { try await follow(id) }
                else if let privateSource {
                    try await session.act(action, privateRoute: TeamRouteUpload(privateSource, photos: attachments))
                } else { try await session.act(action, routeVersionId: id) }
                if action == "publish" || action == "clear" {
                    session.localUpdate(since: value)?.present(using: feedback)
                }
                close()
            } catch { problem = error.localizedDescription }
        }
    }
}

struct TeamRouteMap: View {
    let lines: [[CLLocationCoordinate2D]]
    var body: some View {
        Map(initialPosition: .automatic, interactionModes: [.pan, .zoom]) {
            ForEach(lines.indices, id: \.self) { index in
                MapPolyline(coordinates: lines[index]).stroke(.white, lineWidth: 7)
                MapPolyline(coordinates: lines[index]).stroke(.orange, lineWidth: 4)
            }
            if let start = lines.first?.first, let end = lines.last?.last {
                let gap = CLLocation(latitude: start.latitude, longitude: start.longitude)
                    .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
                Marker(gap < 30 ? L10n.ui("起终点") : L10n.ui("起点"), coordinate: start).tint(.green)
                if gap >= 30 { Marker(L10n.ui("终点"), coordinate: end).tint(.red) }
            }
        }.mapStyle(.standard(elevation: .flat, emphasis: .muted))
    }
}

struct TeamRouteChooser: View {
    let api: DestinationAPI
    let destinationID: String?
    let recordingMode: Bool
    @Environment(ChatRuntime.self) private var runtime
    let active: String?
    let offline: Bool
    let preview: (HikingPublishedRoute) -> Void
    let recommend: (HikingPublishedRoute) -> Void
    private enum Scope: String { case place, nearby, mine }
    @State private var scope: Scope?
    private var tab: Scope { scope ?? (destinationID == nil ? .nearby : .place) }
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var search = ""
    @State private var routes: [HikingPublishedRoute] = []
    @State private var saved: [HikingPublishedRoute] = []
    @State private var downloads: [HikingPublishedRoute] = []
    @State private var entries: [String: HikingGPXFiles.Entry] = [:]
    @State private var selectedID: String?
    @State private var loading = true
    @State private var problem: String?
    @State private var retry = 0
    @State private var opening: String?
    @State private var cursor: String?
    @State private var center: CLLocationCoordinate2D?
    @State private var more = false
    @State private var current: HikingPublishedRoute?
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selected: HikingPublishedRoute? {
        if let selectedID {
            if current?.versionId == selectedID { return current }
            for group in [routes, saved, downloads] {
                if let item = group.first(where: { $0.versionId == selectedID }) { return item }
            }
        }
        return current ?? routes.first ?? saved.first ?? downloads.first
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if loading { ProgressView(L10n.ui("查找线路…")) }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.secondary)
                    Button(L10n.ui("重试")) { retry += 1 }
                }
                if let current { section(L10n.ui("当前正在跟随"), items: [current]) }
                section(tab == .mine ? L10n.ui("我的线路") : query.isEmpty ?
                        (tab == .nearby ? L10n.ui("附近线路") : L10n.ui("地点线路")) : L10n.ui("搜索结果"), items: routes)
                section(L10n.ui("收藏"), items: saved)
                section(L10n.ui("已下载"), items: downloads)
                if cursor != nil {
                    Button(L10n.ui("加载更多")) { more = true }.disabled(more)
                } else if !loading && problem == nil && selected == nil {
                    ContentUnavailableView(L10n.ui("暂无可分享的线路"), systemImage: "map",
                                           description: Text(L10n.ui("试试搜索其他地点或线路名称。")))
                }
            }.padding(.horizontal, 22)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top) { filters }
        .safeAreaInset(edge: .bottom) { actions }
        .disabled(opening != nil)
        .task(id: "\(tab.rawValue)-\(query)-\(retry)-\(destinationID ?? "")-\(api.accountID ?? 0)") { await load() }
        .task(id: more) { if more { await loadMore() } }
        .task(id: opening) { if let opening { await open(opening) } }
    }

    private var filters: some View {
        VStack {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tab == .mine ? L10n.ui("我的线路") : L10n.ui("搜索公开线路"), text: $search).submitLabel(.search)
                if !search.isEmpty {
                    Button(L10n.ui("清除"), systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                }
            }.padding(.horizontal, 14).frame(minHeight: 44)
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
            Picker(L10n.ui("队伍线路"), selection: Binding(get: { tab }, set: { scope = $0; search = "" })) {
                if destinationID != nil { Text(L10n.ui("地点线路")).tag(Scope.place) }
                Text(L10n.ui("附近线路")).tag(Scope.nearby)
                Text(L10n.ui("我的线路")).tag(Scope.mine)
            }.pickerStyle(.segmented)
        }.padding(.horizontal, 20).padding(.vertical, 6).background(.background)
    }

    @ViewBuilder private var actions: some View {
        if let selected {
            let isPrivate = selected.teamOnly == true
            VStack(spacing: 8) {
                HStack(spacing: 14) {
                    if !isPrivate {
                        Button(L10n.ui("预览")) { preview(selected) }.frame(minHeight: 44)
                    }
                    Button {
                        if isPrivate { opening = selected.versionId } else { recommend(selected) }
                    } label: {
                        if opening != nil { ProgressView().frame(maxWidth: .infinity) }
                        else {
                            Text(isPrivate ? L10n.ui("预览并推荐给本队") :
                                    active == selected.versionId ? L10n.ui("已推荐") : L10n.ui("推荐给队友"))
                                .font(.headline).frame(maxWidth: .infinity)
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                        .disabled(offline || active == selected.versionId || loading)
                        .accessibilityIdentifier("team.route.publish")
                }
                Text(offline ? L10n.ui("网络恢复后可发布线路") : isPrivate ?
                     L10n.ui("仅本队可查看轨迹、标记和选中的照片，不公开发布。") :
                     selected.coverage == "complete" ? L10n.ui("队友可自行决定是否跟随") : L10n.ui("仅覆盖部分路段，请留意轨迹中断处"))
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(.horizontal, 22).padding(.vertical, 8).background(.background)
        }
    }

    @ViewBuilder private func section(_ title: String, items: [HikingPublishedRoute]) -> some View {
        if !items.isEmpty {
            let selectedVersion = selected?.versionId
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 7)
                ForEach(items, id: \.versionId) { route in
                    Button { selectedID = route.versionId } label: {
                        HStack {
                            HikingTrailThumbnail(geometry: route.geometry, color: .outingGreen, size: CGSize(width: 72, height: 55))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(route.title).font(.headline)
                                Text(summary(route)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            let checked = selectedVersion == route.versionId
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(checked ? Color.outingGreen : Color.secondary.opacity(0.35))
                        }.frame(minHeight: 78).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if items.last?.versionId != route.versionId { Divider().padding(.leading, 82) }
                }
            }
        }
    }

    private func summary(_ item: HikingPublishedRoute) -> String {
        var values = [RecordingRouteDistance.text(item.distanceM)]
        if item.teamOnly == true { values.append(L10n.ui("仅本队")) }
        if let start = item.startDistanceM { values.append(L10n.ui("距起点 ") + RecordingRouteDistance.text(start)) }
        if let ascent = item.ascentM { values.append(L10n.ui("爬升 {1} m", "\(Int(ascent.rounded()))")) }
        if item.coverage != "complete" { values.append(L10n.ui("部分")) }
        return values.joined(separator: " · ")
    }

    private func open(_ id: String) async {
        defer { if !Task.isCancelled { opening = nil } }
        guard var item = selected, id == item.versionId else { return }
        do {
            if UUID(uuidString: id) != nil {
                item = try await runtime.api.get("plan-live/library/\(id)/")
                guard item.teamOnly == true else { throw ChatFailure.stale }
            } else if let entry = entries[id] {
                let owner = api.accountID
                let files = HikingGPXFiles.library(owner: owner)
                let source = try await HikingGPXFiles.open(files.original(entry), entry: entry)
                let normalized = try await source.document.normalized(system: entry.system, routesOnly: source.document.tracks.isEmpty)
                guard owner == api.accountID else { throw ChatFailure.stale }
                let reference = try normalized.reference(name: entry.name, libraryID: entry.id)
                item.geometry = reference.geometry
                item.waypoints = (reference.markers ?? []).map {
                    .init(id: UUID(), name: $0.name, lon: $0.coordinate.longitude, lat: $0.coordinate.latitude,
                          category: "other", description: nil, photos: [])
                }
            }
            try Task.checkCancellation()
            _ = try TeamRouteUpload(item)
            preview(item)
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func page(_ cursor: String?) async throws -> HikingPage<HikingPublishedRoute> {
        if !query.isEmpty { return try await api.homeRoutes(query: query, limit: 30, cursor: cursor) }
        if tab == .place, let destinationID { return try await api.routes(destination: destinationID, cursor: cursor) }
        guard let center else { throw ChatMapError.location }
        return try await api.nearbyRoutes(center: center, difficulty: "", maxDistance: nil,
                                          maxDuration: nil, maxAscent: nil, cursor: cursor)
    }

    private func append(_ page: HikingPage<HikingPublishedRoute>) {
        var seen = Set(routes.map(\.versionId))
        if let current { seen.insert(current.versionId) }
        routes += page.items.filter { eligible($0) && seen.insert($0.versionId).inserted }
        cursor = page.nextCursor == cursor ? nil : page.nextCursor
    }

    private func eligible(_ item: HikingPublishedRoute) -> Bool {
        item.demo != true && UUID(uuidString: item.versionId) != nil &&
        ["complete", "partial"].contains(item.coverage) && item.distanceM > 0 &&
        (item.geometryObject != nil || item.geometry?.hasValidReferenceGeometry == true)
    }

    private func loadMore() async {
        defer { if !Task.isCancelled { more = false } }
        guard let cursor else { return }
        do {
            let next = try await page(cursor)
            try Task.checkCancellation()
            append(next)
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func load() async {
        loading = true
        more = false
        opening = nil
        problem = nil
        selectedID = nil
        cursor = nil
        current = nil
        routes = []
        saved = []
        downloads = []
        entries = [:]
        defer { if !Task.isCancelled { loading = false } }
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            if recordingMode, query.isEmpty, let ref = recording.publishedReference, !recording.referenceReversed,
               UUID(uuidString: ref.versionId) != nil {
                let value = await api.routePreview(versionID: ref.versionId)
                try Task.checkCancellation()
                if let value, eligible(value) { current = value }
            }
            if tab == .mine { try await loadLibrary(); return }
            if tab == .nearby && query.isEmpty {
                if let here = recording.reliableRecordingFix(at: Date()) { center = here.coordinate }
                else {
                    let fix = try await ChatLocationProbe().sample(forHome: true)
                    try Task.checkCancellation()
                    center = fix.coordinate
                }
            }
            let result = try await page(nil)
            try Task.checkCancellation()
            append(result)
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func loadLibrary() async throws {
        guard let owner = api.accountID else { throw DestinationAPIError.signIn }
        var seen = Set([current?.versionId].compactMap { $0 })
        func keep(_ item: HikingPublishedRoute) -> Bool {
            eligible(item) && (query.isEmpty || (item.title + (item.destinationName ?? "")).localizedCaseInsensitiveContains(query))
                && seen.insert(item.versionId).inserted
        }
        let files = HikingGPXFiles.library(owner: owner)
        let local = try await files.refreshedEntries()
        try Task.checkCancellation()
        let owned = try? await api.allOwnedRoutes()
        try Task.checkCancellation()
        guard owner == api.accountID else { throw ChatFailure.stale }
        let index = HikingLibraryIndex(local: local, remote: owned ?? [], owner: owner, verified: owned != nil)
        for entry in index.routes {
            if let remote = index.owned[entry.id], remote.status == "published" {
                if keep(remote.route) { routes.append(remote.route) }
                continue
            }
            if let remote = index.owned[entry.id], !index.localIDs.contains(entry.id) {
                guard remote.status == "withdrawn", !remote.operatorLocked, keep(remote.route) else { continue }
                var item = remote.route
                item.teamOnly = true
                routes.append(item)
                continue
            }
            guard index.localIDs.contains(entry.id), index.owned[entry.id]?.operatorLocked != true,
                  query.isEmpty || entry.name.localizedCaseInsensitiveContains(query),
                  let summary = entry.summary, summary.distance > 0 else { continue }
            let key = "local-gpx-" + entry.id.uuidString
            let lines = summary.samples.map { line in line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } }
            entries[key] = entry
            routes.append(HikingPublishedRoute(id: key, versionId: key, versionNo: 1, title: entry.name, description: nil,
                difficulty: "", distanceM: summary.distance, ascentM: summary.ascent, estimatedDurationS: nil,
                coverage: lines.count > 1 ? "partial" : "complete", destinationId: nil, routeType: nil,
                geometry: .preview(lines), demo: false, evidence: nil, teamOnly: true, assignmentOrigin: nil))
        }
        downloads = HikingOfflineRouteStore.shared.packages(server: api.baseURL).map(\.route).filter(keep)
        var next: String?
        var cursors = Set<String>()
        repeat {
            let favorites = try await api.favorites(cursor: next)
            try Task.checkCancellation()
            saved += favorites.items.filter(\.available).compactMap(\.route).filter(keep)
            next = favorites.nextCursor
            if let next, !cursors.insert(next).inserted { throw ChatFailure.stale }
        } while next != nil
        if owned == nil { problem = L10n.ui("部分线路暂未加载，请重试。") }
    }
}

private struct TeamRoutePhotos: View {
    let published: [Data]
    let editing: Bool
    @Binding var photos: [Data]
    @Binding var importing: Bool
    @Binding var problem: String?
    @State private var picks: [PhotosPickerItem] = []
    @State private var enlarged: UIImage?

    var body: some View {
        if editing {
            HStack {
                PhotosPicker(selection: $picks, maxSelectionCount: 3, matching: .images) {
                    Label(L10n.ui("附带照片（可选，最多 3 张）"), systemImage: "photo.on.rectangle")
                }.disabled(importing)
                if importing { ProgressView() }
                if !photos.isEmpty {
                    Spacer()
                    Button(L10n.ui("清除")) { picks = []; photos = [] }
                }
            }
            .task(id: picks) {
                guard !picks.isEmpty else { return }
                importing = true
                photos = []
                defer { if !Task.isCancelled { importing = false } }
                do {
                    var selected: [Data] = []
                    for pick in picks {
                        guard let data = try await pick.loadTransferable(type: Data.self) else { throw ChatFailure.image }
                        var jpeg = try await ChatMediaTransfer.jpeg(data, edge: 480)
                        if jpeg.count > 155000 { jpeg = try await ChatMediaTransfer.jpeg(data, edge: 320) }
                        selected.append(jpeg)
                    }
                    try Task.checkCancellation()
                    photos = selected
                } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            }
            .onDisappear { importing = false }
        }
        let images = editing ? photos : published
        if !images.isEmpty {
            HStack {
                ForEach(images.indices, id: \.self) { i in
                    if let image = UIImage(data: images[i]) {
                        Button { enlarged = image } label: {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 86, height: 86)
                                .clipShape(.rect(cornerRadius: 12))
                        }.accessibilityLabel(L10n.ui("查看照片"))
                    }
                }
            }
            .sheet(isPresented: Binding(get: { enlarged != nil }, set: { if !$0 { enlarged = nil } })) {
                if let enlarged { Image(uiImage: enlarged).resizable().scaledToFit().zoomable() }
            }
        }
    }
}
