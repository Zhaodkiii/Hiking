import MapKit
import SwiftUI

struct TeamRouteView: View {
    let session: TrailTeamSession
    let value: PlanLiveSnapshot
    let recordingMode: Bool
    let follow: (String) async throws -> Void
    let close: () -> Void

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
    @State private var pickedPreview: HikingPublishedRoute?

    private var current: TrailTeamRoute? {
        guard recordingMode, let reference = recording.publishedReference, UUID(uuidString: reference.versionId) != nil,
              !recording.referenceReversed else { return nil }
        return TrailTeamRoute(id: reference.versionId, title: reference.title)
    }
    private var target: TrailTeamRoute? { choice ?? value.route ?? (value.isLeader ? current : nil) }
    private var publishing: Bool { value.isLeader && target?.id != value.route?.id }
    private var following: Bool { recording.publishedReference?.versionId == target?.id && !recording.referenceReversed }

    var body: some View {
        Group {
            if value.isLeader && (target == nil || picking) {
                privateRouteNotice.padding(.horizontal, 20)
                TeamRouteChooser(api: runtime.destinationAPI, destinationID: value.destinationId,
                                 active: value.routeVersionId, offline: session.offline, preview: { picked in
                    pickedPreview = picked
                    choice = TrailTeamRoute(id: picked.versionId, title: picked.title)
                    picking = false
                }, recommend: { picked in
                    change("publish", id: picked.versionId)
                })
                if picking { Button("返回线路预览") { picking = false }.frame(minHeight: 44) }
            } else {
                previewContent
            }
        }
        .navigationTitle("队伍线路")
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
        .onChange(of: value.routeVersion) {
            if !busy {
                choice = nil
                picking = false
                problem = "队伍线路已更新，请查看最新版。"
            }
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
                        Button("重新加载") { retry += 1 }
                    } else { ProgressView("正在读取线路…") }
                } else {
                    Label("队长还没有设置线路",
                          systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.headline)
                }
                if value.isLeader { leaderOptions }
                if let target {
                    if publishing {
                        primary("发布到队伍", id: "team.route.publish") {
                            change("publish", id: target.id)
                        }.disabled(session.offline)
                        if choice != nil && value.route != nil {
                            Button("取消选择") { choice = nil }.frame(maxWidth: .infinity, minHeight: 44)
                        }
                    } else if !recordingMode {
                        Text("开始记录后可在地图上跟随这条线路。").font(.footnote).foregroundStyle(.secondary)
                    } else if following && value.adoptedByMe {
                        Label("正在跟随队伍线路", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(HikingDiscoveryStyle.forest)
                    } else {
                        if recording.mapReferenceID != nil && !following {
                            Text("将替换当前跟线，已走轨迹会保留。").font(.footnote).foregroundStyle(.secondary)
                        }
                        primary(following ? "确认采用当前线路" : "跟随线路", id: "team.route.follow") {
                            change("follow", id: target.id)
                        }
                        Button("暂不跟随", action: close).frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                if value.isLeader && value.route != nil && !publishing {
                    Button("取消线路推荐", role: .destructive) { removing = true }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 20)
        }
        .task(id: "\(target?.id ?? "")-\(retry)") {
            route = nil
            errorText = nil
            guard let id = target?.id else { return }
            if let pickedPreview, pickedPreview.versionId == id {
                route = pickedPreview
                return
            }
            let preview = await runtime.destinationAPI.routePreview(versionID: id)
            guard !Task.isCancelled, target?.id == id else { return }
            guard let preview, preview.versionId == id else {
                errorText = "暂时无法显示预览，可重试或直接加载完整线路。"
                return
            }
            route = preview
        }
        .confirmationDialog("取消推荐后，已跟随的队友仍会保留当前线路。", isPresented: $removing, titleVisibility: .visible) {
            Button("取消线路推荐", role: .destructive) { change("clear") }
            Button("返回", role: .cancel) {}
        }
    }

    @ViewBuilder private func routeInfo(_ route: HikingPublishedRoute) -> some View {
        let summary = [publishing ? "待发布" : "队长推荐", RecordingRouteDistance.text(route.distanceM),
                       route.ascentM.map { "爬升 \(Int($0.rounded())) m" }].compactMap { $0 }
        Text(summary.joined(separator: " · ")).foregroundStyle(.secondary).font(.subheadline)
        if let geometry = route.geometry {
            TeamRouteMap(lines: HikingCoordinates.project(geometry.lines)).id(route.versionId)
                .frame(height: 158).clipShape(.rect(cornerRadius: 18))
            if recordingMode, let point = recording.reliableRecordingFix(at: Date()),
               let meters = HikingRouteProximity.meters(from: point.coordinate, to: geometry.lines) {
                Text("距线路直线约 " + RecordingRouteDistance.text(meters)).font(.footnote).foregroundStyle(.secondary)
            }
        }
        if route.coverage != "complete" {
            Label("仅覆盖部分路段，跟线时请留意轨迹中断处", systemImage: "exclamationmark.triangle").font(.footnote)
        }
    }

    @ViewBuilder private var privateRouteNotice: some View {
        if recordingMode && recording.mapReferenceID != nil && current == nil {
            Text("私人轨迹、导入文件和反向跟线仅供本人使用。请选可分享的公开线路。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var leaderOptions: some View {
        if let current, current.id != target?.id {
            Button { choice = current } label: {
                LabeledContent("使用当前线路", value: current.title).frame(minHeight: 44)
            }
        }
        Button { picking = true } label: {
            HStack {
                Text(target == nil ? "选择线路" : "选择其他线路")
                Spacer()
                Image(systemName: "chevron.right").font(.footnote)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("team.route.select")
        privateRouteNotice
        if publishing || target == nil {
            Text("可推荐已公开发布、轨迹有效的完整或部分线路。队友可自行决定是否跟随。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if session.offline { Text("网络恢复后可发布线路").font(.footnote).foregroundStyle(.secondary) }
    }

    private func primary(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
            .accessibilityIdentifier(id)
    }

    private func change(_ action: String, id: String? = nil) {
        guard !busy else { return }
        guard session.team?.id == value.id, session.team?.routeVersion == value.routeVersion else {
            problem = "队伍或推荐线路已变更，请重新进入队伍线路。"
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard session.team?.id == value.id, session.team?.routeVersion == value.routeVersion else {
                    throw ChatFailure.stale
                }
                if action == "follow", let id { try await follow(id) }
                else { try await session.act(action, routeVersionId: id) }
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
                Marker(gap < 30 ? "起终点" : "起点", coordinate: start).tint(.green)
                if gap >= 30 { Marker("终点", coordinate: end).tint(.red) }
            }
        }.mapStyle(.standard(elevation: .flat, emphasis: .muted))
    }
}

struct TeamRouteChooser: View {
    let api: DestinationAPI
    let destinationID: String?
    let active: String?
    let offline: Bool
    let preview: (HikingPublishedRoute) -> Void
    let recommend: (HikingPublishedRoute) -> Void
    @State private var selectedID: String?
    private var selected: HikingPublishedRoute? {
        let all = downloads + saved + routes
        return all.first { $0.versionId == selectedID } ?? all.first
    }
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var search = ""
    @State private var routes: [HikingPublishedRoute] = []
    @State private var saved: [HikingPublishedRoute] = []
    @State private var downloads: [HikingPublishedRoute] = []
    @State private var loading = true
    @State private var problem: String?
    @State private var retry = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if loading { ProgressView("查找线路…") }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.secondary)
                    Button("重试") { retry += 1 }
                }
                section("已下载", items: downloads)
                section("收藏", items: saved)
                section(search.isEmpty ? (destinationID == nil ? "附近与推荐" : "地点线路") : "搜索结果", items: routes)
                if !loading && problem == nil && routes.isEmpty && saved.isEmpty && downloads.isEmpty {
                    ContentUnavailableView("暂无可分享的线路", systemImage: "map", description: Text("试试搜索其他地点或线路名称。"))
                }
            }.padding(.horizontal, 22)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索公开线路", text: $search).submitLabel(.search)
                if !search.isEmpty {
                    Button("清除", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                }
            }.padding(.horizontal, 14).frame(minHeight: 44)
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
                .padding(.horizontal, 20).padding(.vertical, 6).background(.background)
        }
        .safeAreaInset(edge: .bottom) {
            if let selected {
                VStack(spacing: 8) {
                    HStack(spacing: 14) {
                        Button("预览") { preview(selected) }.frame(minHeight: 44)
                        Button { recommend(selected) } label: {
                            Text(active == selected.versionId ? "已推荐" : "推荐给队友").font(.headline).frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                            .disabled(offline || active == selected.versionId || loading)
                            .accessibilityIdentifier("team.route.publish")
                    }
                    Text(offline ? "网络恢复后可发布线路" : selected.coverage == "complete" ? "队友可自行决定是否跟随" : "仅覆盖部分路段，请留意轨迹中断处")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.horizontal, 22).padding(.vertical, 8).background(.background)
            }
        }
        .task(id: "\(search)-\(retry)") { await load() }
    }

    @ViewBuilder private func section(_ title: String, items: [HikingPublishedRoute]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 7)
                ForEach(items, id: \.versionId) { route in
                    Button { selectedID = route.versionId } label: {
                        HStack {
                            HikingTrailThumbnail(geometry: route.geometry, color: .outingGreen, size: CGSize(width: 72, height: 55))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(route.title).font(.headline)
                                Text([RecordingRouteDistance.text(route.distanceM), route.ascentM.map { "爬升 \(Int($0.rounded())) m" }, route.coverage == "complete" ? nil : "部分"]
                                    .compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            let checked = selected?.versionId == route.versionId
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(checked ? Color.outingGreen : Color.secondary.opacity(0.35))
                        }.frame(minHeight: 78).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if items.last?.versionId != route.versionId { Divider().padding(.leading, 82) }
                }
            }
        }
    }

    private func load() async {
        loading = true
        problem = nil
        saved = []
        routes = []
        defer { if !Task.isCancelled { loading = false } }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var found = Set<String>()
        func keep(_ item: HikingPublishedRoute) -> Bool {
            guard destinationID == nil || item.destinationId == destinationID,
                  item.demo != true, UUID(uuidString: item.versionId) != nil,
                  ["complete", "partial"].contains(item.coverage), item.distanceM > 0 else { return false }
            return found.insert(item.versionId).inserted
        }
        downloads = HikingOfflineRouteStore.shared.packages(server: api.baseURL).map(\.route).filter {
            (query.isEmpty || ($0.title + ($0.destinationName ?? "")).localizedCaseInsensitiveContains(query)) && keep($0)
        }
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            if query.isEmpty {
                let favorites = try? await api.favorites()
                try Task.checkCancellation()
                saved = (favorites?.items ?? []).filter(\.available).compactMap(\.route).filter(keep)
            }
            let page: HikingPage<HikingPublishedRoute>
            if query.isEmpty, let destinationID {
                page = try await api.routes(destination: destinationID)
            } else if query.isEmpty, let here = recording.reliableRecordingFix(at: Date()) {
                page = try await api.nearbyRoutes(center: here.coordinate, difficulty: "", maxDistance: nil,
                                                  maxDuration: nil, maxAscent: nil, cursor: nil)
            } else { page = try await api.homeRoutes(query: query, limit: 30) }
            try Task.checkCancellation()
            routes = page.items.filter(keep)
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}
