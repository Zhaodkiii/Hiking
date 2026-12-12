import MapKit
import SwiftUI

@MainActor @Observable
private final class DiscoveryResults<Item: Decodable> {
    var items: [Item] = []
    var cursor: String?
    var cachedAt: Date?
    var loading = true
    var error: String?
    private var requestID = UUID()

    func reset() {
        requestID = UUID()
        items = []
        cursor = nil
        error = nil
        cachedAt = nil
        loading = true
    }

    func load(more: Bool, fetch: (String?, @escaping (Date?) -> Void) async throws -> HikingPage<Item>) async {
        if more && (cursor == nil || loading) { return }
        let id = UUID()
        requestID = id
        let position = more ? cursor : nil
        if !more { items = []; cursor = nil; cachedAt = nil }
        error = nil
        loading = true
        do {
            var cacheDate: Date?
            let page = try await fetch(position) { cacheDate = $0 }
            try Task.checkCancellation()
            guard requestID == id else { return }
            items.append(contentsOf: page.items)
            cursor = page.nextCursor
            cachedAt = cacheDate
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct HikingDestinationDiscoveryView: View {
    let api: DestinationAPI
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var query = ""
    @State private var region: String
    @State private var showsSearch: Bool
    @State private var regions: [HikingRegion] = []
    @State private var places = DiscoveryResults<HikingDestination>()
    @State private var trails = DiscoveryResults<HikingPublishedRoute>()
    @State private var displayedKey: [String]?
    @State private var regionsError = false

    init(api: DestinationAPI, selectRoute: ((HikingPublishedRoute) -> Void)? = nil,
         initialRegion: String = "", startSearching: Bool = false) {
        self.api = api
        self.selectRoute = selectRoute
        _region = State(initialValue: initialRegion)
        _showsSearch = State(initialValue: startSearching)
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchKey: [String] { [term, region] }

    var body: some View {
        List {
            if displayedKey != searchKey {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                if !term.isEmpty, !trails.items.isEmpty || trails.error != nil {
                    Section("线路") {
                        ForEach(trails.items) { route in
                            NavigationLink {
                                HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                            } label: { HikingPublicRouteRow(route: route, showsVersion: false) }
                            .accessibilityIdentifier("hikingDiscovery.route.\(route.id)")
                        }
                        pageFooter(trails, moreTitle: "更多线路") { await loadTrails(more: $0) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                }
                if !places.items.isEmpty || places.error != nil {
                    Section(term.isEmpty ? "浏览目的地" : "目的地") {
                        ForEach(places.items) { destination in
                            NavigationLink {
                                HikingDestinationDetailView(api: api, initial: destination, selectRoute: selectRoute)
                            } label: {
                                HikingDiscoveryDestinationRow(
                                    destination: destination,
                                    region: regions.first { $0.regionCode == destination.regionCode }?.name ?? destination.regionCode
                                )
                            }
                            .accessibilityIdentifier("hikingDiscovery.destination.\(destination.id)")
                        }
                        pageFooter(places, moreTitle: "更多目的地") { await loadPlaces(more: $0) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                }
                if places.loading || (!term.isEmpty && trails.loading) {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else if places.items.isEmpty && places.error == nil &&
                            (term.isEmpty || (trails.items.isEmpty && trails.error == nil)) {
                    ContentUnavailableView(
                        term.isEmpty ? "这个地区暂无目的地" : "没有找到相关线路或目的地",
                        systemImage: "magnifyingglass",
                        description: Text("试试其他名称，或切换到全部地区。")
                    ).listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HikingDiscoveryStyle.paper)
        .tint(HikingDiscoveryStyle.forest)
        .navigationTitle("找徒步线路")
        .searchable(text: $query, isPresented: $showsSearch, prompt: "搜索地点或线路")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("地区", selection: $region) {
                        Text("全部地区").tag("")
                        ForEach(regions) { Text($0.name).tag($0.regionCode) }
                    }
                    if regionsError { Button("重新加载地区") { Task { await loadRegions() } } }
                } label: {
                    Label(regions.first { $0.regionCode == region }?.name ?? "全部地区", systemImage: "map")
                        .labelStyle(.titleAndIcon)
                }
                .accessibilityLabel("选择地区")
            }
        }
        .task(id: searchKey) {
            if !term.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await refresh()
        }
        .task { await loadRegions() }
        .refreshable { await refresh() }
    }

    @ViewBuilder
    private func pageFooter<T>(_ page: DiscoveryResults<T>, moreTitle: String,
                               reload: @escaping (Bool) async -> Void) -> some View {
        if let date = page.cachedAt { HikingBrowseCacheNotice(date: date) }
        if let error = page.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                Button("重试") { Task { await reload(page.cursor != nil) } }
            }
        } else if page.cursor != nil {
            Button(moreTitle) { Task { await reload(true) } }.disabled(page.loading)
        }
    }

    private func refresh() async {
        if displayedKey != searchKey {
            places.reset()
            trails.reset()
            displayedKey = searchKey
        }
        async let destinations: Void = loadPlaces(more: false)
        async let routes: Void = loadTrails(more: false)
        _ = await (destinations, routes)
    }

    private func loadPlaces(more: Bool) async {
        let query = term, area = region
        await places.load(more: more) { cursor, cache in
            try await api.destinations(query: query, region: area, cursor: cursor, onCache: cache)
        }
    }

    private func loadTrails(more: Bool) async {
        let query = term, area = region
        guard !query.isEmpty else { return }
        await trails.load(more: more) { cursor, cache in
            try await api.homeRoutes(query: query, region: area, limit: 12, cursor: cursor, onCache: cache)
        }
    }

    private func loadRegions() async {
        var choices: [HikingRegion] = []
        var cursor: String?
        do {
            repeat {
                let page = try await api.regions(cursor: cursor)
                try Task.checkCancellation()
                choices.append(contentsOf: page.items)
                cursor = page.nextCursor
            } while cursor != nil && choices.count < 500
            regions = choices
            regionsError = false
        } catch {
            if !Task.isCancelled { regionsError = true }
        }
    }
}

struct HikingDestinationDetailView: View {
    let api: DestinationAPI
    let initial: HikingDestination
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @Environment(\.hikingPlanningActions) private var planning
    @State private var destination: HikingDestination?
    @State private var filters = HikingDiscoveryRouteFilters()
    @State private var showsFilters = false
    @State private var nearby = false
    @State private var routes: [HikingPublishedRoute] = []
    @State private var more: String?
    @State private var error: String?
    @State private var detailError: String?
    @State private var unavailable = false
    @State private var cachedArea: Date?
    @State private var cachedRoutes: Date?
    @State private var loading = true
    private var current: HikingDestination { destination ?? initial }

    var body: some View {
        Group {
            if unavailable {
                ContentUnavailableView("目的地已不可访问", systemImage: "mountain.2")
            } else {
                List {
                    if let planningAPI = planning.api {
                        NavigationLink {
                            HikingPlanDiscoveryView(api: planningAPI, initialDestination: current)
                        } label: {
                            Label("查看此目的地的同行计划", systemImage: "person.2")
                        }
                        .listRowBackground(HikingDiscoveryStyle.card)
                    }
                    Section {
                        if let summary = current.summary, !summary.isEmpty {
                            Text(summary).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if current.center != nil {
                            Picker("线路范围", selection: $nearby) {
                                Text("这里的线路").tag(false)
                                Text("附近起点").tag(true)
                            }.pickerStyle(.segmented)
                        }
                        HStack {
                            Button { showsFilters = true } label: {
                                Label(filters.count == 0 ? "筛选" : "筛选（\(filters.count)）", systemImage: "slider.horizontal.3")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("hikingDiscovery.filters")
                            Spacer()
                            if routes.contains(where: { $0.geometry?.lines.contains { $0.count >= 2 } == true }) {
                                NavigationLink {
                                    HikingRouteBrowseMap(api: api, routes: routes, title: "线路地图", selectRoute: selectRoute)
                                } label: {
                                    Label("地图查看", systemImage: "map").frame(minHeight: 44)
                                }
                                .accessibilityIdentifier("hikingDiscovery.routeMap")
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        if filters.count > 0 { Text(filters.summary).font(.caption).foregroundStyle(.secondary) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                    Section(nearby ? "20 km 内的线路起点" : "徒步线路 · \(current.publishedRouteCount) 条") {
                        if let cachedRoutes { HikingBrowseCacheNotice(date: cachedRoutes) }
                        if let error {
                            Text(error).foregroundStyle(.secondary)
                            Button("重新加载线路") { Task { await load(after: nil) } }
                        }
                        if routes.isEmpty && !loading && error == nil {
                            Text("当前条件下没有线路。").foregroundStyle(.secondary)
                            if filters.count > 0 {
                                Button("清除筛选") { filters = HikingDiscoveryRouteFilters() }
                            }
                        }
                        ForEach(routes) { route in
                            NavigationLink {
                                HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                            } label: { HikingPublicRouteRow(route: route, showsVersion: false) }
                        }
                        if let more { Button("加载更多") { Task { await load(after: more) } }.disabled(loading) }
                        if loading { ProgressView().frame(maxWidth: .infinity) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                    if current.center != nil || current.geometry != nil {
                        DisclosureGroup("目的地范围") {
                            HikingDestinationMapPreview(geometry: current.geometry, center: current.center)
                        }
                        .listRowBackground(HikingDiscoveryStyle.card)
                    }
                    if let cachedArea { HikingBrowseCacheNotice(date: cachedArea) }
                    if let detailError { Text(detailError).font(.footnote).foregroundStyle(.secondary) }

                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(HikingDiscoveryStyle.paper)
            }
        }
        .tint(HikingDiscoveryStyle.forest)
        .navigationTitle(current.name)
        .sheet(isPresented: $showsFilters) {
            HikingDiscoveryFilterSheet(draft: filters) { filters = $0 }
        }
        .task { await loadDestination() }
        .task(id: filter) { await load(after: nil) }
        .refreshable {
            await loadDestination()
            await load(after: nil)
        }
    }

    private func loadDestination() async {
        do {
            destination = try await api.destination(initial.id) { cachedArea = $0 }
            detailError = nil
            unavailable = false
        } catch {
            if !Task.isCancelled { detailError = error.localizedDescription }
            if case DestinationAPIError.http(404, _) = error { unavailable = true }
        }
    }

    private struct FilterKey: Equatable {
        let destination: String
        let filters: HikingDiscoveryRouteFilters
        let nearby: Bool
    }

    private var filter: FilterKey { FilterKey(destination: current.id, filters: filters, nearby: nearby) }

    private func load(after cursor: String?) async {
        let requestedFilter = filter
        error = nil
        loading = true
        if cursor == nil {
            routes = []
            more = nil
            cachedRoutes = nil
        }
        do {
            let response: HikingPage<HikingPublishedRoute>
            var cacheDate: Date?
            let maximumDistance = filters.distance == 0 ? nil : filters.distance
            let maximumDuration = filters.duration == 0 ? nil : filters.duration
            let maximumAscent = filters.ascent == 0 ? nil : filters.ascent
            if nearby, let center = current.center {
                response = try await api.nearbyRoutes(center: center, difficulty: filters.difficulty, maxDistance: maximumDistance,
                                                      maxDuration: maximumDuration, maxAscent: maximumAscent, cursor: cursor) { cacheDate = $0 }
            } else {
                response = try await api.routes(destination: current.id, difficulty: filters.difficulty, maxDistance: maximumDistance,
                                                maxDuration: maximumDuration, maxAscent: maximumAscent, cursor: cursor) { cacheDate = $0 }
            }
            try Task.checkCancellation()
            guard requestedFilter == filter else { return }
            cachedRoutes = cacheDate
            routes = cursor == nil ? response.items : routes + response.items
            more = response.nextCursor
            loading = false
        } catch {
            guard !Task.isCancelled, requestedFilter == filter else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }
}

struct HikingPublicRouteRow: View {
    let route: HikingPublishedRoute
    var showsVersion = true

    private var distance: String {
        route.distanceM < 1_000 ? "\(Int(route.distanceM.rounded())) m" : String(format: "%.1f km", route.distanceM / 1_000)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HikingTrailThumbnail(geometry: route.geometry)
            VStack(alignment: .leading, spacing: 5) {
                Text(route.title).font(.headline)
                Text([route.difficultyTitle, distance, route.ascentM.map { "爬升 \(Int($0.rounded())) m" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let meters = route.startDistanceM {
                    Text("\(route.destinationName ?? "目的地") · 起点相距 \(meters / 1000, specifier: "%.1f") km")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let name = route.destinationName {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
                if showsVersion { Text("第 \(route.versionNo) 版").font(.caption).foregroundStyle(.secondary) }
                if route.demo == true {
                    Label("示意线路 · 不可用于实地参考", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if route.coverage != "complete" {
                    Text("部分线路").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct HikingTrailThumbnail: View {
    let geometry: HikingGeometry?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(HikingDiscoveryStyle.muted)
            if let segments = geometry?.lines, !segments.isEmpty {
                Canvas { context, size in
                    let segments = segments.map { $0.map { MKMapPoint($0) } }
                    let bounds = segments.joined().reduce(MKMapRect.null) { result, point in
                        result.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
                    }
                    guard !bounds.isNull else { return }
                    let scale = min(size.width / bounds.width, size.height / bounds.height)
                    var path = Path()
                    var start: CGPoint?
                    for segment in segments {
                        for (index, point) in segment.enumerated() {
                            let pixel = CGPoint(x: size.width / 2 + (point.x - bounds.midX) * scale,
                                                y: size.height / 2 + (point.y - bounds.midY) * scale)
                            if index == 0 { path.move(to: pixel) } else { path.addLine(to: pixel) }
                            if start == nil { start = pixel }
                        }
                    }
                    context.stroke(path, with: .color(HikingDiscoveryStyle.forest),
                                   style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                    if let start {
                        context.fill(Path(ellipseIn: CGRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5)),
                                     with: .color(HikingDiscoveryStyle.forest))
                    }
                }.padding(9)
            } else {
                Image(systemName: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .foregroundStyle(HikingDiscoveryStyle.forest)
            }
        }
        .frame(width: 52, height: 52)
        .accessibilityHidden(true)
    }
}

struct HikingBrowseCacheNotice: View {
    let date: Date

    var body: some View {
        Label("缓存于 " + date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock.arrow.circlepath")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
