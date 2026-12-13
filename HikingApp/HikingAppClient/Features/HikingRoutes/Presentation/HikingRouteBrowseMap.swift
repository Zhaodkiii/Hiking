import MapKit
import SwiftUI

private enum TrailLayer: String {
    case all = "全部", trails = "线路", sights = "景观", services = "服务"
}

private enum TrailSelection: Hashable {
    case route(String)
    case point(String)
}

private struct TrailMapContent {
    struct Trail: Identifiable {
        var id: String { route.versionId }
        let route: HikingPublishedRoute
        let lines: [[CLLocationCoordinate2D]]
        let color: Color
    }

    struct Pin: Identifiable {
        var id: String { layer.rawValue + point.id }
        let point: HikingDestinationPoint
        let coordinate: CLLocationCoordinate2D
        let layer: TrailLayer
    }

    let trails: [Trail]
    let pins: [Pin]
    let boundary: [[CLLocationCoordinate2D]]
    let center: CLLocationCoordinate2D?
    let name: String?

    init(routes: [HikingPublishedRoute], destination: HikingDestination?, preview: Bool = false) {
        var mapped: [Trail] = []
        for (index, route) in routes.enumerated() {
            guard let source = route.geometry?.lines else { continue }
            let lines = HikingCoordinates.project(source).filter { $0.count >= 2 }
            guard !lines.isEmpty else { continue }
            mapped.append(Trail(route: route, lines: lines, color: HikingTrailPalette.color(at: index)))
            if preview && mapped.count == 3 { break }
        }
        trails = mapped
        func pins(_ points: [HikingDestinationPoint]?, layer: TrailLayer) -> [Pin] {
            (points ?? []).compactMap { point in
                guard let coordinate = point.coordinate else { return nil }
                return Pin(point: point, coordinate: HikingCoordinates.display(coordinate), layer: layer)
            }
        }
        self.pins = pins(destination?.guide?.sights, layer: .sights)
            + pins(destination?.guide?.services, layer: .services)
        let rings = destination?.geometry?.polygons.compactMap { polygon in
            polygon.first?.compactMap(HikingGeometry.coordinate)
        } ?? []
        boundary = trails.isEmpty && self.pins.isEmpty ? HikingCoordinates.project(rings).filter { $0.count >= 2 } : []
        center = destination?.center.map { HikingCoordinates.display($0) }
        name = destination?.name
    }

    var isEmpty: Bool { trails.isEmpty && pins.isEmpty && center == nil && boundary.isEmpty }

    var layers: [TrailLayer] {
        var result: [TrailLayer] = []
        if !trails.isEmpty { result.append(.trails) }
        if pins.contains(where: { $0.layer == .sights }) { result.append(.sights) }
        if pins.contains(where: { $0.layer == .services }) { result.append(.services) }
        return result.count > 1 ? [.all] + result : []
    }
}

private struct TrailLayerPicker: View {
    let layers: [TrailLayer]
    @Binding var layer: TrailLayer

    var body: some View {
        if !layers.isEmpty {
            Picker("地图图层", selection: $layer) {
                ForEach(layers, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: layers) {
                if !layers.contains(layer) { layer = .all }
            }
        }
    }
}

private struct TrailMap: View {
    let content: TrailMapContent
    let layer: TrailLayer
    let interactive: Bool
    @Binding var selection: TrailSelection?
    @State private var camera = MapCameraPosition.automatic

    var body: some View {
        Map(position: $camera, interactionModes: interactive ? .all : [], selection: $selection) {
            if layer == .all || layer == .trails {
                ForEach(content.trails) { trail in
                    let selected = selection == .route(trail.id)
                    let width: CGFloat = selected ? 6 : 3
                    ForEach(Array(trail.lines.enumerated()), id: \.offset) { _, line in
                        MapPolyline(coordinates: line)
                            .stroke(.white, style: StrokeStyle(lineWidth: width + 2.5, lineCap: .round, lineJoin: .round))
                        MapPolyline(coordinates: line)
                            .stroke(trail.color, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                            .tag(TrailSelection.route(trail.id))
                    }
                    if let start = trail.lines.first?.first {
                        Marker(trail.route.title, systemImage: "figure.hiking", coordinate: start)
                            .tint(trail.color)
                            .tag(TrailSelection.route(trail.id))
                            .annotationTitles(.hidden)
                    }
                }
            }
            ForEach(content.pins) { pin in
                if layer == .all || layer == pin.layer {
                    Marker(pin.point.name, systemImage: pin.layer == .sights ? "mountain.2.fill" : "info",
                           coordinate: pin.coordinate)
                        .tint(pin.layer == .sights ? Color.indigo : Color.gray)
                        .tag(TrailSelection.point(pin.id))
                }
            }
            ForEach(Array(content.boundary.enumerated()), id: \.offset) { _, line in
                MapPolyline(coordinates: line).stroke(.blue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
            if content.trails.isEmpty, content.pins.isEmpty, let center = content.center {
                Marker(content.name ?? "地点", coordinate: center)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControls {
            if interactive {
                MapCompass()
                MapScaleView()
            }
        }
        .onChange(of: layer) { camera = .automatic }
        .onChange(of: content.trails.count) { camera = .automatic }
    }
}

struct HikingDestinationMapSection: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var routeCursor: String? = nil
    var relation: PlaceRelation = .all
    @State private var layer = TrailLayer.all

    var body: some View {
        let content = TrailMapContent(routes: routes, destination: destination, preview: true)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("地点地图").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !content.isEmpty {
                    NavigationLink {
                        fullMap()
                    } label: {
                        HStack(spacing: 4) {
                            Text("全屏查看")
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                    }
                }
            }
            if content.isEmpty {
                Label("暂无可展示的地图位置", systemImage: "map").foregroundStyle(.secondary)
            } else {
                TrailLayerPicker(layers: content.layers, layer: $layer)
                NavigationLink {
                    fullMap()
                } label: {
                    TrailMap(content: content, layer: layer, interactive: false, selection: .constant(nil))
                        .allowsHitTesting(false)
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全屏查看\(destination.name)地图")
                if !content.trails.isEmpty && (layer == .all || layer == .trails) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 18) {
                            ForEach(content.trails) { trail in
                                NavigationLink {
                                    fullMap(selected: trail.id)
                                } label: {
                                    HStack(spacing: 6) {
                                        Capsule().fill(trail.color).frame(width: 14, height: 3)
                                        Text(trail.route.title).font(.caption)
                                    }
                                    .frame(minHeight: 44)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .padding(.vertical, -8)
                }
            }
        }
        .tint(.blue)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 20)
    }

    private func fullMap(selected: String? = nil) -> some View {
        HikingRouteBrowseMap(api: api, routes: routes, title: destination.name, selectRoute: selectRoute,
                             destination: destination, routeCursor: routeCursor, filters: .init(relation: relation), layer: layer, selected: selected)
    }
}

struct HikingRouteBrowseMap: View {
    let api: DestinationAPI
    @State private var content: TrailMapContent
    @State private var routeCursor: String?
    @State private var loading = false
    @State private var loadFailed = false
    @State private var cachedAt: Date?
    @State private var routes: [HikingPublishedRoute]
    private let destination: HikingDestination?
    private let routeSource: HikingDestination?
    private let filters: HikingDiscoveryRouteFilters
    private let nearby: Bool
    let title: String
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var layer: TrailLayer
    @State private var selection: TrailSelection?

    init(api: DestinationAPI, routes: [HikingPublishedRoute], title: String,
         selectRoute: ((HikingPublishedRoute) -> Void)? = nil, destination: HikingDestination? = nil,
         routeCursor: String? = nil, routeSource: HikingDestination? = nil,
         filters: HikingDiscoveryRouteFilters = .init(), nearby: Bool = false) {
        self.init(api: api, routes: routes, title: title, selectRoute: selectRoute,
                  destination: destination, routeCursor: routeCursor, routeSource: routeSource,
                  filters: filters, nearby: nearby, layer: .all, selected: nil)
    }

    fileprivate init(api: DestinationAPI, routes: [HikingPublishedRoute], title: String,
                     selectRoute: ((HikingPublishedRoute) -> Void)?, destination: HikingDestination?,
                     routeCursor: String?, routeSource: HikingDestination? = nil,
                     filters: HikingDiscoveryRouteFilters = .init(), nearby: Bool = false,
                     layer: TrailLayer, selected: String?) {
        self.api = api
        self.title = title
        self.selectRoute = selectRoute
        self.destination = destination
        self.routeSource = routeSource ?? destination
        self.filters = filters
        self.nearby = nearby
        _routes = State(initialValue: routes)
        _routeCursor = State(initialValue: routeCursor)
        _content = State(initialValue: TrailMapContent(routes: routes, destination: destination))
        _layer = State(initialValue: layer)
        _selection = State(initialValue: selected.map(TrailSelection.route))
    }

    private var currentTrail: TrailMapContent.Trail? {
        guard layer == .all || layer == .trails else { return nil }
        if case .point = selection { return nil }
        return content.trails.first { selection == .route($0.id) } ?? content.trails.first
    }

    var body: some View {
        Group {
            if content.isEmpty {
                ContentUnavailableView("当前线路没有地图轨迹", systemImage: "map")
            } else {
                TrailMap(content: content, layer: layer, interactive: true, selection: $selection)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        TrailLayerPicker(layers: content.layers, layer: $layer)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.horizontal, 16)
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if currentTrail != nil || selection != nil || loadFailed || cachedAt != nil {
                            VStack(alignment: .leading, spacing: 6) { detail }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .frame(maxWidth: 520, alignment: .leading)
                                .background(.regularMaterial, in: .rect(cornerRadius: 20))
                                .padding(.horizontal, 16).padding(.bottom, 8)
                        }
                    }
                    .onChange(of: layer) { selection = nil }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: loading) {
            if loading { await loadNextPage() }
        }
        .toolbar {
            if routeCursor != nil && routeSource != nil {
                ToolbarItem(placement: .primaryAction) {
                    if loading {
                        ProgressView()
                    } else {
                        Button(loadFailed ? "重试" : "加载更多") { loading = true }
                    }
                }
            }
            if content.trails.count > 1 && (layer == .all || layer == .trails) {
                ToolbarItem(placement: .primaryAction) {
                    Menu("切换线路", systemImage: "list.bullet") {
                        ForEach(content.trails) { trail in
                            Button { selection = .route(trail.id) } label: {
                                if currentTrail?.id == trail.id {
                                    Label(trail.route.title, systemImage: "checkmark")
                                } else {
                                    Text(trail.route.title)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func loadNextPage() async {
        defer { loading = false }
        guard let routeSource, let routeCursor else { return }
        do {
            var cache: Date?
            let page = try await filters.fetchPage(api: api, destination: routeSource, nearby: nearby,
                                                  cursor: routeCursor) { cache = $0 }
            try Task.checkCancellation()
            var known = Set(routes.map(\.versionId))
            routes += page.items.filter { known.insert($0.versionId).inserted }
            content = TrailMapContent(routes: routes, destination: destination)
            self.routeCursor = page.nextCursor
            cachedAt = cache ?? cachedAt
            loadFailed = false
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }

    @ViewBuilder private var detail: some View {
        if loadFailed {
            Text("更多线路加载失败，请重试。").font(.footnote)
        } else if let cachedAt {
            HikingBrowseCacheNotice(date: cachedAt)
        }
        if let trail = currentTrail {
            NavigationLink {
                HikingPublishedRouteView(api: api, initial: trail.route, selectRoute: selectRoute)
            } label: {
                HikingDestinationTrailRow(route: trail.route, color: trail.color)
            }
            .buttonStyle(.plain)
        } else if let pin = content.pins.first(where: { selection == .point($0.id) }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(pin.point.name).font(.headline)
                if let description = pin.point.description {
                    Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                }
            }
        }
    }
}
