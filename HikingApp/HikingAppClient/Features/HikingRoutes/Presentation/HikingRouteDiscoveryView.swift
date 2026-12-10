import SwiftUI

struct HikingDestinationDiscoveryView: View {
    let api: DestinationAPI
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var query = ""
    @State private var region: String
    @State private var showsSearch: Bool
    @State private var regions: [HikingRegion] = []
    @State private var destinations: [HikingDestination] = []
    @State private var routes: [HikingPublishedRoute] = []
    @State private var searchRoutes = false
    @State private var cachedAt: Date?
    @State private var cursor: String?
    @State private var busy = true
    @State private var error: String?

    init(api: DestinationAPI, selectRoute: ((HikingPublishedRoute) -> Void)? = nil,
         initialRegion: String = "", startSearching: Bool = false) {
        self.api = api
        self.selectRoute = selectRoute
        _region = State(initialValue: initialRegion)
        _showsSearch = State(initialValue: startSearching)
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var showingRoutes: Bool { !term.isEmpty && searchRoutes }
    private var searchKey: [String] { [term, region, String(showingRoutes)] }

    var body: some View {
        List {
            Section {
                if !regions.isEmpty {
                    Picker("地区", selection: $region) {
                        Text("全部地区").tag("")
                        ForEach(regions) { Text($0.name).tag($0.regionCode) }
                    }
                } else {
                    TextField("地区代码（选填）", text: $region)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if !term.isEmpty {
                    Picker("搜索结果", selection: $searchRoutes) {
                        Text("目的地").tag(false)
                        Text("线路").tag(true)
                    }.pickerStyle(.segmented)
                }
            }.listRowBackground(HikingDiscoveryStyle.card)
            if let cachedAt { HikingBrowseCacheNotice(date: cachedAt) }
            if let error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await load(after: nil) } }
                }
            } else if !busy && (showingRoutes ? routes.isEmpty : destinations.isEmpty) {
                ContentUnavailableView(showingRoutes ? "没有匹配的线路" : "没有匹配的目的地", systemImage: "map",
                                       description: Text("试试其他名称或切换地区。"))
                    .listRowBackground(HikingDiscoveryStyle.paper)
            }
            if showingRoutes {
                Section("线路结果") {
                    ForEach(routes) { route in
                        NavigationLink {
                            HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                        } label: { HikingPublicRouteRow(route: route) }
                        .listRowBackground(HikingDiscoveryStyle.card)
                    }
                }
            } else {
                Section(term.isEmpty ? "浏览目的地" : "目的地结果") {
                    ForEach(destinations) { destination in
                        NavigationLink {
                            HikingDestinationDetailView(api: api, initial: destination, selectRoute: selectRoute)
                        } label: {
                            HikingDiscoveryDestinationRow(
                                destination: destination,
                                region: regions.first { $0.regionCode == destination.regionCode }?.name ?? destination.regionCode
                            )
                        }
                        .accessibilityIdentifier("hikingDiscovery.destination.\(destination.id)")
                        .listRowBackground(HikingDiscoveryStyle.card)
                    }
                }
            }
            if let cursor { Button("加载更多") { Task { await load(after: cursor) } }.disabled(busy) }
            if busy { ProgressView().frame(maxWidth: .infinity).listRowBackground(HikingDiscoveryStyle.paper) }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HikingDiscoveryStyle.paper)
        .tint(HikingDiscoveryStyle.forest)
        .navigationTitle("找徒步线路")
        .searchable(text: $query, isPresented: $showsSearch, prompt: "搜索地点、别名或线路")
        .task(id: searchKey) {
            await load(after: nil, debounce: !term.isEmpty || !region.isEmpty)
        }
        .task {
            guard regions.isEmpty else { return }
            var position: String?
            do {
                repeat {
                    let page = try await api.regions(cursor: position)
                    try Task.checkCancellation()
                    regions.append(contentsOf: page.items)
                    position = page.nextCursor
                } while position != nil && regions.count < 500
            } catch {
                // Region selection remains available by code if the dictionary cannot load.
            }
        }
        .refreshable { await load(after: nil) }
    }

    private func load(after cursor: String?, debounce: Bool = false) async {
        let request = searchKey
        let showRoutes = showingRoutes
        busy = true
        error = nil
        if cursor == nil {
            cachedAt = nil
            destinations = []
            routes = []
            self.cursor = nil
        }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(300)) }
            var cacheDate: Date?
            if showRoutes {
                let response = try await api.homeRoutes(query: request[0], region: request[1], limit: 20, cursor: cursor) { cacheDate = $0 }
                try Task.checkCancellation()
                guard request == searchKey else { return }
                routes = cursor == nil ? response.items : routes + response.items
                self.cursor = response.nextCursor
            } else {
                let response = try await api.destinations(query: request[0], region: request[1], cursor: cursor) { cacheDate = $0 }
                try Task.checkCancellation()
                guard request == searchKey else { return }
                destinations = cursor == nil ? response.items : destinations + response.items
                self.cursor = response.nextCursor
            }
            cachedAt = cacheDate
            busy = false
        } catch {
            guard !Task.isCancelled, request == searchKey else { return }
            self.error = error.localizedDescription
            busy = false
        }
    }
}

struct HikingDestinationDetailView: View {
    let api: DestinationAPI
    let initial: HikingDestination
    let selectRoute: ((HikingPublishedRoute) -> Void)?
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
                    Section {
                        if current.center != nil || current.geometry != nil {
                            HikingDestinationMapPreview(geometry: current.geometry, center: current.center)
                        }
                        if let summary = current.summary, !summary.isEmpty { Text(summary) }
                        Text(current.geometry == nil ? "范围待补充" : "地图显示目的地的归类范围")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let cachedArea { HikingBrowseCacheNotice(date: cachedArea) }
                        if let detailError { Text(detailError).foregroundStyle(.secondary) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                    Section {
                        if current.center != nil {
                            Picker("线路范围", selection: $nearby) {
                                Text("所属线路").tag(false)
                                Text("附近起点").tag(true)
                            }.pickerStyle(.segmented)
                        }
                        Button { showsFilters = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "slider.horizontal.3")
                                    .foregroundStyle(HikingDiscoveryStyle.forest)
                                    .frame(width: 37, height: 37)
                                    .background(HikingDiscoveryStyle.muted, in: .rect(cornerRadius: 10))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("筛选线路").font(.headline)
                                    Text(filters.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("hikingDiscovery.filters")
                        if routes.contains(where: { $0.geometry?.lines.contains { $0.count >= 2 } == true }) {
                            NavigationLink {
                                HikingRouteBrowseMap(api: api, routes: routes,
                                                     title: nearby ? "附近线路地图" : "所属线路地图",
                                                     selectRoute: selectRoute)
                            } label: {
                                Label("在地图查看", systemImage: "map")
                            }
                            .accessibilityIdentifier("hikingDiscovery.routeMap")
                        }
                    }.listRowBackground(HikingDiscoveryStyle.card)
                    Section(nearby ? "20 km 内的线路起点" : "所属线路（\(current.publishedRouteCount) 条）") {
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
                            } label: { HikingPublicRouteRow(route: route) }
                        }
                        if let more { Button("加载更多") { Task { await load(after: more) } }.disabled(loading) }
                        if loading { ProgressView().frame(maxWidth: .infinity) }
                    }.listRowBackground(HikingDiscoveryStyle.card)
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

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if route.demo != true {
                Image(systemName: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .font(.headline).foregroundStyle(HikingDiscoveryStyle.forest)
                    .frame(width: 36, height: 36)
                    .background(HikingDiscoveryStyle.muted, in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(route.title).font(.headline)
                Text("\(route.difficultyTitle) · \(route.distanceM / 1000, specifier: "%.1f") km · 第 \(route.versionNo) 版")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let meters = route.startDistanceM {
                    Text("\(route.destinationName ?? "目的地") · 起点相距 \(meters / 1000, specifier: "%.1f") km")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let name = route.destinationName {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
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

struct HikingPublishedRouteView: View {
    let api: DestinationAPI
    let initial: HikingPublishedRoute
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var version: HikingPublishedRoute?
    @State private var cachedVersion: Date?
    @State private var unavailable = false
    @State private var error: String?
    private var route: HikingPublishedRoute { version ?? initial }

    var body: some View {
        Group {
            if unavailable {
                ContentUnavailableView("该线路版本已不可访问", systemImage: "map")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let geometry = route.geometry {
                            HikingDestinationMapPreview(geometry: nil, line: geometry)
                                .accessibilityLabel("线路地图，标出起点和终点")
                        } else if error == nil {
                            ProgressView("正在读取线路").frame(maxWidth: .infinity, minHeight: 180)
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            Text(route.title).font(.title.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text("\(route.difficultyTitle) · \(route.destinationName ?? "目的地") · 第 \(route.versionNo) 版")
                                .font(.subheadline).foregroundStyle(.secondary)
                            HikingDiscoveryMetricGrid(route: route)
                            if let routeType = route.routeType {
                                let names = ["loop": "环线", "out_and_back": "往返", "point_to_point": "穿越"]
                                LabeledContent("线路类型", value: names[routeType] ?? routeType)
                                    .font(.subheadline)
                            }
                            if route.demo == true {
                                Label("示意线路 · 不可用于实地参考", systemImage: "info.circle")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if route.coverage != "complete" {
                                Label("部分线路", systemImage: "point.3.connected.trianglepath.dotted")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let cachedVersion { HikingBrowseCacheNotice(date: cachedVersion) }
                            if let error {
                                Text(error).font(.footnote).foregroundStyle(.secondary)
                                Button("重新加载") { Task { await load() } }
                            }
                            if let description = route.description, !description.isEmpty {
                                Divider()
                                Text("线路说明").font(.headline).accessibilityAddTraits(.isHeader)
                                Text(description).font(.body).foregroundStyle(.secondary)
                            }
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(HikingDiscoveryStyle.card, in: .rect(cornerRadius: 22))
                    }
                    .padding(16)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if cachedVersion == nil, error == nil, let selectRoute, let version, version.demo != true,
                       version.geometry?.lines.contains(where: { $0.count >= 2 }) == true {
                        Button {
                            selectRoute(version)
                        } label: {
                            Label("以此线路为参考记录", systemImage: "figure.hiking")
                                .font(.headline)
                                .frame(maxWidth: 455, minHeight: 44)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(HikingDiscoveryStyle.action)
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("hikingRoute.useAsReference")
                        .padding(.vertical, 8).padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                    }
                }
            }
        }
        .background(HikingDiscoveryStyle.paper)
        .tint(HikingDiscoveryStyle.forest)
        .navigationTitle("线路详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: initial.versionId) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            version = try await api.routeVersion(initial.versionId) { cachedVersion = $0 }
            error = nil
            unavailable = false
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
            if case DestinationAPIError.http(404, _) = error { unavailable = true }
        }
    }
}

private struct HikingBrowseCacheNotice: View {
    let date: Date

    var body: some View {
        Label("缓存于 " + date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock.arrow.circlepath")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
