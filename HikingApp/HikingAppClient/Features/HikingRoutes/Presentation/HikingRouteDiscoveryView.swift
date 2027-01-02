import MapKit
import SwiftUI

@MainActor @Observable
final class DiscoveryResults<Item: Decodable> {
    var items: [Item] = []
    var cursor: String?
    var cachedAt: Date?
    var loading = true
    var error: String?
    private var requestID = UUID()
    private var completedCursors = Set<String>()

    func reset() {
        requestID = UUID()
        completedCursors.removeAll()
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
        defer { if requestID == id { loading = false } }
        error = nil
        loading = true
        do {
            var cacheDate: Date?
            let page = try await HikingDiscoveryReader.$preview.withValue({ [weak self] snapshot, date in
                guard let self, !more, requestID == id, let page = snapshot as? HikingPage<Item> else { return }
                items = page.items
                cachedAt = date
            }) {
                try await fetch(position) { cacheDate = $0 }
            }
            try Task.checkCancellation()
            guard requestID == id else { return }
            if !more { items = []; completedCursors.removeAll() }
            if let position { completedCursors.insert(position) }
            var seen = Set(items.compactMap(Self.identity))
            items.append(contentsOf: page.items.filter { item in
                guard let key = Self.identity(item) else { return true }
                return seen.insert(key).inserted
            })
            cursor = page.nextCursor.flatMap { completedCursors.contains($0) ? nil : $0 }
            cachedAt = more ? cachedAt ?? cacheDate : cacheDate
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            if case DestinationAPIError.http(let code, _) = error, [401,403,404,410].contains(code) {
                items = []; cachedAt = nil; cursor = nil
            }
            if more, case DestinationAPIError.http(let code, _) = error, [400,409,422].contains(code) {
                cursor = nil
                guard HikingDiscoveryReader.intent != .localOnly else {
                    self.error = L10n.ui("列表已更新，联网后请刷新。")
                    return
                }
                await HikingDiscoveryReader.$intent.withValue(.refresh) {
                    await load(more: false, fetch: fetch)
                }
            } else if !(error is CancellationError) {
                self.error = error.localizedDescription
            }
        }
    }

    private static func identity(_ item: Item) -> String? {
        (item as? HikingPublishedRoute)?.id ?? (item as? HikingDestination)?.id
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
                    Section(L10n.ui("线路")) {
                        ForEach(trails.items) { route in
                            NavigationLink {
                                HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                            } label: {
                        VStack(alignment: .leading) {
                            HikingPublicRouteRow(route: route, showsVersion: false)
                        }
                    }
                            .accessibilityIdentifier("hikingDiscovery.route.\(route.id)")
                        }
                        pageFooter(trails, moreTitle: L10n.ui("更多线路")) { await loadTrails(more: $0) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                }
                if !places.items.isEmpty || places.error != nil {
                    Section(term.isEmpty ? L10n.ui("浏览目的地") : L10n.ui("目的地")) {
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
                        pageFooter(places, moreTitle: L10n.ui("更多目的地")) { await loadPlaces(more: $0) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                }
                if places.loading || (!term.isEmpty && trails.loading) {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else if places.items.isEmpty && places.error == nil &&
                            (term.isEmpty || (trails.items.isEmpty && trails.error == nil)) {
                    ContentUnavailableView(
                        term.isEmpty ? L10n.ui("这个地区暂无目的地") : L10n.ui("没有找到相关线路或目的地"),
                        systemImage: "magnifyingglass",
                        description: Text(L10n.ui("试试其他名称，或切换到全部地区。"))
                    ).listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HikingDiscoveryStyle.paper)
        .tint(HikingDiscoveryStyle.forest)
        .navigationTitle(L10n.ui("找徒步线路"))
        .searchable(text: $query, isPresented: $showsSearch, prompt: L10n.ui("搜索地点或线路"))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    HikingDestinationDetailSavedList(api: api, selectRoute: selectRoute)
                } label: {
                    Label(L10n.ui("本机收藏的地点"), systemImage: "bookmark")
                }
                Menu {
                    Picker(L10n.ui("地区"), selection: $region) {
                        Text(L10n.ui("全部地区")).tag("")
                        ForEach(regions) { Text($0.name).tag($0.regionCode) }
                    }
                    if regionsError { Button(L10n.ui("重新加载地区")) { Task { await loadRegions() } } }
                } label: {
                    Label(regions.first { $0.regionCode == region }?.name ?? L10n.ui("全部地区"), systemImage: "map")
                        .labelStyle(.titleAndIcon)
                }
                .accessibilityLabel(L10n.ui("选择地区"))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingDiscoveryChanged)) { notice in
            if notice.object as? Bool == true { places.reset(); trails.reset() }
            Task { await refresh() }
        }
        .task(id: searchKey) {
            if !term.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await refresh()
        }
        .task { await loadRegions() }
        .refreshable { await HikingDiscoveryReader.$intent.withValue(.refresh) { await refresh() } }
    }

    @ViewBuilder
    private func pageFooter<T>(_ page: DiscoveryResults<T>, moreTitle: String,
                               reload: @escaping (Bool) async -> Void) -> some View {
        if let date = page.cachedAt { HikingBrowseCacheNotice(date: date) }
        if let error = page.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                Button(L10n.ui("重试")) { Task { await reload(page.cursor != nil) } }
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
    @State private var showOuting = false
    @State private var plazaDay: Date?
    let api: DestinationAPI
    let initial: HikingDestination
    let selectRoute: ((HikingPublishedRoute) -> Void)?

    var homeGallery: HomePlaceGallery? = nil
    @State private var destination: HikingDestination?
    @State private var relation: PlaceRelation = .all
    @State private var refreshID = UUID()
    @State private var resolvedRegion: HikingRegion?
    @State private var loadedRelation: PlaceRelation?
    @State private var routes = DiscoveryResults<HikingPublishedRoute>()
    @State private var detailError: String?
    @State private var unavailable = false
    @State private var cachedArea: Date?
    @State private var selection: RouteSelection?
    private var current: HikingDestination { destination ?? initial }
    private var activeGallery: HomePlaceGallery? {
        current.id == homeGallery?.source.id ? homeGallery : nil
    }

    private struct RouteSelection: Identifiable, Hashable {
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }

        let id = UUID()
        let filters: HikingDiscoveryRouteFilters
        let nearby: Bool
    }

    var body: some View {
        Group {
            if unavailable {
                ContentUnavailableView(L10n.ui("目的地已不可访问"), systemImage: "mountain.2")
            } else {
                HikingDestinationDetailContent(
                    api: api, destination: current, relation: $relation, refreshID: refreshID, region: current.regionName ?? resolvedRegion?.name,
                    cachedAt: cachedArea, detailError: detailError,
                    routes: routes.items, cachedRoutes: routes.cachedAt,
                    routeError: routes.error, loading: routes.loading, selectRoute: selectRoute,
                    showAll: { filters, nearby in
                        var selected = filters
                        selected.relation = relation
                        selection = RouteSelection(filters: selected, nearby: nearby)
                    },
                    retryDetail: { Task { await loadDestination() } },
                    retryRoutes: { Task { await loadRoutes() } }, homeGallery: activeGallery,
                    selectedDate: $plazaDay, onCreate: { showOuting = true }
                )
            }
        }
        .tint(Color(uiColor: .systemBlue))
        .navigationDestination(item: $selection) { request in
            HikingDestinationRouteList(api: api, destination: current, selectRoute: selectRoute,
                                       filters: request.filters, nearby: request.nearby)
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingDestinationAccessRevoked)) { notice in
            guard let id = notice.object as? UUID, id == UUID(uuidString: initial.id) else { return }
            unavailable = true
            showOuting = false
            destination = nil
            selection = nil
            routes.reset()
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingDiscoveryChanged)) { notice in
            guard !unavailable else { return }
            if notice.object as? Bool == true { routes.reset() }
            Task { await loadRoutes() }
        }
        .task { if destination == nil { await loadDestination() } }
        .task(id: relation) {
            if loadedRelation != relation { routes.reset() }
            await loadRoutes()
        }
        .task(id: destination?.regionCode) { await loadRegion() }
        .refreshable {
            refreshID = UUID()
            PlazaCalendar.shared.invalidate()
            await HikingDiscoveryReader.$intent.withValue(.refresh) {
                async let detail: Void = loadDestination()
                async let trails: Void = loadRoutes()
                _ = await (detail, trails)
            }
        }
        .modifier(OutingComposerPresentation(api: api, place: .init(id: current.id, name: current.name),
                                             route: nil, showOuting: $showOuting, plazaDay: $plazaDay))
    }

    private func loadRegion() async {
        // Older servers and saved destinations may only provide the region code.
        guard let destination, destination.regionName == nil else { return }
        let code = destination.regionCode
        guard !code.isEmpty, resolvedRegion?.regionCode != code else { return }
        resolvedRegion = nil
        let page = try? await api.regions(query: code)
        guard !Task.isCancelled else { return }
        resolvedRegion = page?.items.first { $0.regionCode == code }
    }

    private func loadRoutes() async {
        loadedRelation = relation
        await routes.load(more: false) { cursor, cache in
            try await api.routes(destination: initial.id, relation: relation, gallery: activeGallery == nil, cursor: cursor, onCache: cache)
        }
    }

    private func loadDestination() async {
        do {
            var cachedAt: Date?
            let detail = try await HikingDiscoveryReader.$preview.withValue({ snapshot, date in
                guard let place = snapshot as? HikingDestination, place.id == initial.id else { return }
                destination = place
                cachedArea = date
            }) { try await api.destination(initial.id) { cachedAt = $0 } }
            try Task.checkCancellation()
            destination = detail
            cachedArea = cachedAt
            detailError = nil
            unavailable = false
        } catch {
            guard !Task.isCancelled else { return }
            detailError = error.localizedDescription
            if case DestinationAPIError.http(let code, _) = error, [401,403,404,410].contains(code) { unavailable = true }
        }
    }
}

struct HikingDestinationRouteList: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State var filters: HikingDiscoveryRouteFilters
    @State var nearby: Bool
    @State private var showsFilters = false
    @State private var routes = DiscoveryResults<HikingPublishedRoute>()

    private struct Query: Equatable {
        let filters: HikingDiscoveryRouteFilters
        let nearby: Bool
    }

    var body: some View {
        List {
            if destination.center != nil {
                Picker(L10n.ui("线路范围"), selection: $nearby) {
                    Text(L10n.ui("这里的线路")).tag(false)
                    Text(L10n.ui("附近起点")).tag(true)
                }.pickerStyle(.segmented).listRowSeparator(.hidden)
            }
            if !nearby {
                PlaceRelationPicker(selection: $filters.relation).listRowSeparator(.hidden)
            }
            if filters.count > 0 {
                Text(filters.summary).font(.caption).foregroundStyle(.secondary)
            }
            Section(nearby ? L10n.ui("20 km 内的线路起点") : L10n.ui("徒步线路")) {
                if let date = routes.cachedAt { HikingBrowseCacheNotice(date: date) }
                ForEach(routes.items) { route in
                    NavigationLink {
                        HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                    } label: { HikingPublicRouteRow(route: route, showsVersion: false) }
                    .accessibilityIdentifier("hikingDiscovery.route.\(route.id)")
                }
                if routes.loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let error = routes.error {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.ui("重新加载线路")) { Task { await load(more: routes.cursor != nil) } }
                } else if routes.cursor != nil {
                    Button(L10n.ui("加载更多")) { Task { await load(more: true) } }
                } else if routes.items.isEmpty {
                    Text(L10n.ui("当前条件下没有线路。")).foregroundStyle(.secondary)
                    if filters.count > 0 {
                        Button(L10n.ui("清除筛选")) { filters = HikingDiscoveryRouteFilters() }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(destination.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showsFilters = true } label: {
                    Label(filters.count == 0 ? L10n.ui("筛选") : L10n.ui("筛选（{1}）", "\(filters.count)"),
                          systemImage: filters.count == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityIdentifier("hikingDiscovery.filters")
                if routes.items.contains(where: { $0.geometry?.lines.contains { $0.count >= 2 } == true }) {
                    NavigationLink {
                        HikingRouteBrowseMap(api: api, routes: routes.items, title: L10n.ui("线路地图"), selectRoute: selectRoute,
                                             routeCursor: routes.cursor, routeSource: destination, filters: filters, nearby: nearby)
                    } label: { Label(L10n.ui("地图查看"), systemImage: "map") }
                    .accessibilityIdentifier("hikingDiscovery.routeMap")
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            HikingDiscoveryFilterSheet(draft: filters) { filters = $0 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingDiscoveryChanged)) { notice in
            if notice.object as? Bool == true { routes.reset() }
            Task { await load() }
        }
        .task(id: Query(filters: filters, nearby: nearby)) { routes.reset(); await load() }
        .refreshable { await HikingDiscoveryReader.$intent.withValue(.refresh) { await load() } }
    }

    private func load(more: Bool = false) async {
        let filters = filters, nearby = nearby
        await routes.load(more: more) { cursor, cache in
            try await filters.fetchPage(api: api, destination: destination, nearby: nearby,
                                        cursor: cursor, onCache: cache)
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
                Text([route.difficultyTitle, distance, route.ascentM.map { L10n.ui("爬升 {1} m", "\(Int($0.rounded()))") }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let meters = route.startDistanceM {
                    Text(L10n.ui("{1} · 起点相距 {2} km", "\(route.destinationName ?? L10n.ui("目的地"))", String(format: "%.1f", locale: .current, meters / 1000)))
                        .font(.caption).foregroundStyle(.secondary)
                } else if let name = route.destinationName {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
                if let match = route.placeMatch { Text(match.summary).font(.footnote).foregroundStyle(.secondary) }
                if showsVersion { Text(L10n.ui("第 {1} 版", "\(route.versionNo)")).font(.caption).foregroundStyle(.secondary) }
                if route.demo == true {
                    Label(L10n.ui("示意线路 · 不可用于实地参考"), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if route.coverage != "complete" {
                    Text(L10n.ui("部分线路")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

struct HikingBrowseCacheNotice: View {
    let date: Date

    var body: some View {
        Label(L10n.ui("上次更新于 ") + date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock.arrow.circlepath")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
