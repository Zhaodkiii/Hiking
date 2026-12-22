import Charts
import MapKit
import SwiftUI

extension HikingPublishedRoute {
    var detailTitle: String {
        let name = title.replacingOccurrences(of: #"^\d{4}-\d{2}-\d{2}\s*"#, with: "", options: .regularExpression)
        return name.isEmpty ? title : name
    }
}

struct HikingRouteDetailContent {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    let isLoading: Bool
    let weather: HikingRouteWeather

    private let inset: CGFloat = 20
    private var lines: [[CLLocationCoordinate2D]] {
        (route.geometry?.lines ?? []).filter { $0.count >= 2 }
    }

    @ViewBuilder var cover: some View {
        if let photo = route.publicAlbum.first {
            GeometryReader { proxy in
                HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId,
                                           width: proxy.size.width, height: proxy.size.height,
                                           showsLoadingStatus: false)
            }.frame(height: 318).clipped()
                .overlay(alignment: .bottomTrailing) {
                    NavigationLink {
                        HikingRoutePhotoStrip(api: api, route: route, photos: route.publicAlbum, title: route.title, showsGrid: true)
                            .wrapInAlbum()
                    } label: {
                        Label("\(route.publicAlbum.count)", systemImage: "photo").font(.subheadline.bold())
                            .foregroundStyle(.white).padding(10).background(.black.opacity(0.42), in: .capsule)
                    }.padding(.trailing, inset).padding(.bottom, 28)
                }
        } else if !lines.isEmpty {
            HikingRouteDetailMap(route: route, api: api, lines: lines, waypoints: route.waypoints ?? [],
                                 isPartial: route.coverage != "complete", isInteractive: false)
                .safeAreaInset(edge: .top) { Color.clear.frame(height: 86) }
                .frame(height: 315)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("线路轨迹地图")
        } else {
            Color(uiColor: .secondarySystemBackground)
                .frame(height: 225)
                .overlay {
                    if isLoading {
                        ProgressView("正在读取轨迹").padding(.top, 96)
                    } else {
                        Label("暂无可显示的轨迹", systemImage: "map")
                            .foregroundStyle(.secondary).padding(.top, 96)
                    }
                }
        }
    }

    var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(route.detailTitle).font(.title.bold()).foregroundStyle(HikingDiscoveryStyle.forest)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Text([route.destinationName, routeTypeTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(route.description?.contains("粗分") == true ? "预估" + route.difficultyTitle : route.difficultyTitle)
                    .font(.caption.bold()).foregroundStyle(HikingDiscoveryStyle.forest)
                    .padding(.horizontal, 10).padding(.vertical, 4).background(HikingDiscoveryStyle.muted, in: .capsule)
            }
            HikingRouteDetailMetrics(route: route).padding(.vertical, 4)
            if route.description?.contains("未实地核验") == true {
                Label("线路尚未实地核验", systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
            if Self.trailhead(for: route) != nil {
                HikingRouteWeatherCard(weather: weather, compact: true)
            }
        }
        .padding(.horizontal, inset).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemBackground), in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .padding(.top, -18)
    }

    var track: some View {
        HikingRouteDetailTrackSection(route: route, api: api, lines: lines)
            .padding(.horizontal, inset)
            .padding(.vertical, 17)
    }

    var traffic: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("如何到达")
                .hikingRouteSectionTitle()
                .padding(.bottom, 7)
            if let start = lines.first?.first, let end = lines.last?.last {
                let center = HikingCoordinates.mapPoint(start)
                let camera = MapCameraPosition.region(MKCoordinateRegion(center: center, latitudinalMeters: 1150, longitudinalMeters: 1150))
                Map(initialPosition: camera, interactionModes: []) {
                    Marker("起点", coordinate: center).tint(HikingDiscoveryStyle.action)
                }
                .id(coordinateLabel(start))
                .frame(height: 210).clipShape(.rect(cornerRadius: 18))
                .overlay(alignment: .topTrailing) {
                    NavigationLink {
                        Map(initialPosition: camera) {
                            Marker("起点", coordinate: center).tint(HikingDiscoveryStyle.action)
                        }.navigationTitle("线路起点").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .frame(width: 44, height: 44).background(.regularMaterial, in: .circle)
                    }.accessibilityLabel("展开起点地图").padding(8)
                }.padding(.vertical, 8)
                HikingRouteDetailRow(title: isClosed(start, end) ? (route.coverage == "complete" ? "起点与终点" : "轨迹起终点") : "起点",
                                     detail: coordinateLabel(start), symbol: "location.circle") {
                    Button {
                        UIPasteboard.general.string = String(format: "%.5f, %.5f", start.latitude, start.longitude)
                    } label: {
                        Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
                    }.accessibilityLabel("复制起点坐标")
                }
                if !isClosed(start, end) {
                    rowDivider
                    HikingRouteDetailRow(title: route.coverage == "complete" ? "终点" : "已记录轨迹终点",
                                         detail: coordinateLabel(end), symbol: "flag") { EmptyView() }
                }
            } else {
                HikingRouteDetailRow(title: "起终点", detail: "暂无坐标", symbol: "location.circle") { EmptyView() }
            }
            rowDivider
            let title = routeTypeTitle == "穿越" ? "公交、停车与返程" : "公交与停车"
            HikingRouteDetailRow(title: title, detail: "暂无已核实的交通信息", symbol: "bus") { EmptyView() }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 18)
    }

    var preparation: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("行前须知").hikingRouteSectionTitle().padding(.bottom, 12)
            let water = waypointNames(for: ["water"])
            Label {
                Text(water == nil ? "路况、补水及下撤点尚未核实。出发前请确认实际情况。" : "路况及下撤点尚未核实。出发前请确认实际情况。")
                    .font(.subheadline).lineSpacing(3)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.orange)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.09), in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.orange.opacity(0.32)) }
            if let hazards = waypointNames(for: ["hazard", "danger"]) {
                HikingRouteDetailRow(title: "风险提示", detail: "线路点位：\(hazards)",
                                     symbol: "exclamationmark.triangle") { EmptyView() }
                rowDivider
            }
            if let water {
                HikingRouteDetailRow(title: "补水", detail: "线路点位：\(water)", symbol: "drop") { EmptyView() }
            }
            if Self.trailhead(for: route) != nil {
                HikingRouteWeatherCard(weather: weather).padding(.top, 14)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 18)
    }

    static func trailhead(for route: HikingPublishedRoute) -> CLLocationCoordinate2D? {
        guard route.demo != true else { return nil }
        return route.geometry?.lines.first(where: { $0.count >= 2 })?.first
    }

    static func openTrailhead(for route: HikingPublishedRoute) {
        guard let coordinate = trailhead(for: route) else { return }
        let place = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
                              address: nil)
        place.name = "\(route.title) 起点"
        place.openInMaps()
    }

    private func waypointNames(for categories: Set<String>) -> String? {
        let names = (route.waypoints ?? [])
            .filter { categories.contains($0.category) }
            .map(\.name)
        return names.isEmpty ? nil : names.joined(separator: "、")
    }

    private var routeTypeTitle: String? {
        switch route.routeType {
        case "loop": "环线"
        case "out_and_back": "往返"
        case "point_to_point": "穿越"
        default: nil
        }
    }

    private func coordinateLabel(_ coordinate: CLLocationCoordinate2D) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5))
        return "\(coordinate.latitude.formatted(format)), \(coordinate.longitude.formatted(format))"
    }
}

private struct HikingRouteDetailMetrics: View {
    let route: HikingPublishedRoute
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicType.isAccessibilitySize ? 245 : 135), spacing: 12)],
                  alignment: .leading, spacing: 14) {
            distance
            if route.ascentM != nil { climb }
            if route.estimatedDurationS != nil { duration }
            if route.elevationProfile?.contains(where: { !$0.isEmpty }) == true { highest }
        }
    }

    private var distance: some View {
        metric("总里程", value: route.distanceM.isFinite ? (route.distanceM / 1_000)
            .formatted(.number.precision(.fractionLength(1))) : nil, unit: "km")
    }

    private var climb: some View {
        metric("累计爬升", value: route.ascentM.map {
            $0.formatted(.number.precision(.fractionLength(0)))
        }, unit: "m")
    }

    private var duration: some View {
        let time = route.estimatedDurationS.map {
            Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated,
                                                  maximumUnitCount: 2))
        }
        return metric("参考用时", value: time)
    }

    private var highest: some View {
        let altitude = (route.elevationProfile ?? []).joined().lazy.map(\.altitudeM).filter(\.isFinite).max()
        return metric("最高海拔", value: altitude.map { $0.formatted(.number.precision(.fractionLength(0))) }, unit: "m")
    }

    private func metric(_ title: String, value: String?, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "—")
                    .font(.title.weight(.semibold).monospacedDigit()).minimumScaleFactor(0.65)
                if value != nil, let unit {
                    Text(unit).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(value == nil ? "暂无数据" : [value, unit].compactMap { $0 }.joined(separator: " "))
    }
}

private struct HikingRouteDetailTrackSection: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    let lines: [[CLLocationCoordinate2D]]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !route.publicAlbum.isEmpty && !lines.isEmpty {
                Text("线路轨迹").hikingRouteSectionTitle()
                HikingRouteDetailMap(route: route, api: api, lines: lines, waypoints: route.waypoints ?? [],
                                     isPartial: route.coverage != "complete", isInteractive: false)
                    .frame(height: 276).clipShape(RoundedRectangle(cornerRadius: 18))
            }
            HStack {
                Text("海拔变化").hikingRouteSectionTitle()
                Spacer(minLength: 10)
                mapButton
            }
            HikingRouteDetailElevation(profile: route.elevationProfile ?? [])
            Divider().padding(.vertical, 2)
            if let description = route.description?.replacingOccurrences(of: "开发样本。", with: "").trimmingCharacters(in: .whitespacesAndNewlines),
               !description.isEmpty {
                Text(description)
                    .font(.body)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HikingRoutePublicContent(route: route, api: api)
        }
    }

    @ViewBuilder private var mapButton: some View {
        if !lines.isEmpty {
            NavigationLink {
                map(interactive: true)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("线路轨迹")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("查看地图", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("hikingRoute.fullMap")
        }
    }

    private func map(interactive: Bool) -> some View {
        HikingRouteDetailMap(route: route, api: api, lines: lines, waypoints: route.waypoints ?? [],
                             isPartial: route.coverage != "complete", isInteractive: interactive)
    }
}

enum RouteCardCamera {
    static func bounds(_ lines: [[CLLocationCoordinate2D]]) -> MKMapRect? {
        var bounds = MKMapRect.null
        for line in lines {
            for point in line where CLLocationCoordinate2DIsValid(point) {
                let p = MKMapPoint(point)
                guard p.x.isFinite, p.y.isFinite else { continue }
                bounds = bounds.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
            }
        }
        guard !bounds.isNull, bounds.width < MKMapRect.world.width / 2 else { return nil }
        let margin = 60 * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: bounds.midX, y: bounds.midY).coordinate.latitude)
        return bounds.insetBy(dx: -max(margin, bounds.width * 0.18), dy: -max(margin, bounds.height * 0.32))
    }

    static func initial(_ lines: [[CLLocationCoordinate2D]]) -> MapCameraPosition {
        if let rect = bounds(lines) { return .rect(rect) }
        return .automatic
    }
}

struct HikingRouteDetailMap: View {
    private let lines: [[CLLocationCoordinate2D]]
    @State private var camera: MapCameraPosition
    private let waypoints: [HikingOfflineWaypoints.Waypoint]
    private let start: CLLocationCoordinate2D?
    private let end: CLLocationCoordinate2D?
    private let closes: Bool
    let isPartial: Bool
    let isInteractive: Bool

    let route: HikingPublishedRoute
    let api: DestinationAPI
    @State private var selectedID: UUID?
    @State private var selectedGroup: WaypointGroup?
    @State private var visibleWidth: Double?

    private struct WaypointGroup: Identifiable {
        var points: [HikingOfflineWaypoints.Waypoint]
        let coordinate: CLLocationCoordinate2D

        var id: UUID { points[0].id }
        var hasPhotos: Bool { !points[0].photos.isEmpty }
        var photos: [HikingOfflineWaypoints.Waypoint.Photo] {
            var seen = Set<UUID>()
            return points.flatMap(\.photos).filter { seen.insert($0.id).inserted }
        }
        var title: String {
            if points.count == 1 { return points[0].name }
            return hasPhotos ? "\(photos.count) 张照片" : "\(points.count) 个标记"
        }
    }

    init(route: HikingPublishedRoute, api: DestinationAPI, lines: [[CLLocationCoordinate2D]], waypoints: [HikingOfflineWaypoints.Waypoint],
         isPartial: Bool, isInteractive: Bool) {
        self.route = route
        self.api = api
        let projected = HikingCoordinates.project(lines)
        self.lines = projected
        // Anchor a static card to its route, independent of marker grouping and selection changes.
        _camera = State(initialValue: isInteractive ? .automatic : RouteCardCamera.initial(projected))
        self.waypoints = waypoints
        self.isPartial = isPartial
        self.isInteractive = isInteractive
        let first = lines.first?.first
        let last = lines.last?.last
        start = first.map(HikingCoordinates.mapPoint)
        end = last.map(HikingCoordinates.mapPoint)
        closes = first.flatMap { start in last.map { isClosed(start, $0) } } ?? false
    }

    var body: some View {
        GeometryReader { geometry in
            routeMap(groups: isInteractive ? groups(for: geometry.size.width) : [])
        }
    }

    private func routeMap(groups: [WaypointGroup]) -> some View {
        Map(position: $camera, interactionModes: isInteractive ? [.pan, .zoom] : [], selection: $selectedID) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.count >= 2 {
                    MapPolyline(coordinates: line)
                        .stroke(.white, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: line)
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }
            if let direction {
                Annotation("行进方向", coordinate: direction.coordinate, anchor: .center) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(direction.angle))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Color.accentColor, in: .circle)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 1.25) }
                }
                .annotationTitles(.hidden)
            }
            if let start {
                let title = closes ? (isPartial ? "轨迹起终点" : "起终点") : "起点"
                Annotation(title, coordinate: start, anchor: .bottom) {
                    endpoint(title, symbol: "location.fill")
                }
                .annotationTitles(.hidden)
            }
            if let end, !closes {
                let title = isPartial ? "轨迹终点" : "终点"
                Annotation(title, coordinate: end, anchor: .bottom) {
                    endpoint(title, symbol: "flag.fill")
                }
                .annotationTitles(.hidden)
            }
            ForEach(groups) { group in
                Marker(group.title, systemImage: group.hasPhotos ? "camera.fill" : "mappin",
                       coordinate: group.coordinate)
                    .tint(group.hasPhotos ? .indigo : .orange)
                    .annotationTitles(group.points.count > 1 ? .visible : .hidden)
                    .tag(group.id)
            }
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            let width = context.rect.width
            guard width.isFinite, width > 0 else { return }
            if let old = visibleWidth, abs(old - width) < 0.01 * old { return }
            visibleWidth = width
        }
        .onChange(of: selectedID) { _, id in
            guard let id else { return }
            selectedGroup = groups.first { $0.id == id }
        }
        .sheet(item: $selectedGroup, onDismiss: { selectedID = nil }) { group in
            groupDetails(group)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .mapStyle(.standard(elevation: isInteractive ? .realistic : .flat, pointsOfInterest: .excludingAll))
        .mapControls {
            if isInteractive {
                MapCompass()
                MapScaleView()
            }
        }
    }

    private func groups(for width: CGFloat) -> [WaypointGroup] {
        let radius = width > 0 ? (visibleWidth ?? 0) / Double(width) * 44 : 0
        let worldWidth = MKMapRect.world.width
        var groups: [WaypointGroup] = []
        for point in waypoints {
            guard let location = point.location else { continue }
            let coordinate = HikingCoordinates.mapPoint(location)
            let position = MKMapPoint(coordinate)
            let index = groups.firstIndex { group in
                guard group.hasPhotos == !point.photos.isEmpty else { return false }
                let anchor = MKMapPoint(group.coordinate)
                let dx = abs(position.x - anchor.x)
                return hypot(min(dx, worldWidth - dx), position.y - anchor.y) <= radius
            }
            if let index {
                groups[index].points.append(point)
            } else {
                groups.append(WaypointGroup(points: [point], coordinate: coordinate))
            }
        }
        return groups
    }

    private func groupDetails(_ group: WaypointGroup) -> some View {
        NavigationStack {
            Group {
                if group.hasPhotos {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if group.points.count == 1, let point = group.points.first {
                                if let mileage = point.mileage {
                                    Text(mileage).font(.subheadline).foregroundStyle(.secondary)
                                }
                                if let note = point.description, !note.isEmpty { Text(note) }
                            }
                            HikingRoutePhotoStrip(api: api, route: route, photos: group.photos,
                                                  title: group.title, showsGrid: true)
                        }
                        .padding(12)
                    }
                } else {
                    List(group.points) { point in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(point.name).font(.headline)
                            if let mileage = point.mileage {
                                Text(mileage).font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let note = point.description, !note.isEmpty { Text(note) }
                        }
                    }
                }
            }
            .navigationTitle(group.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { selectedGroup = nil }
                }
            }
        }
    }

    private var direction: (coordinate: CLLocationCoordinate2D, angle: Double)? {
        guard let line = lines.first(where: { $0.count >= 2 }) else { return nil }
        let midwayIndex = (line.count - 1) / 2
        for index in midwayIndex ..< line.count - 1 {
            let from = line[index]
            let to = line[index + 1]
            var deltaLon = to.longitude - from.longitude
            if deltaLon > 180 { deltaLon -= 360 }
            if deltaLon < -180 { deltaLon += 360 }
            let dy = to.latitude - from.latitude
            guard deltaLon != 0 || dy != 0 else { continue }
            let middle = MKMapPoint(x: (MKMapPoint(from).x + MKMapPoint(to).x) / 2,
                                    y: (MKMapPoint(from).y + MKMapPoint(to).y) / 2)
            let position = abs(to.longitude - from.longitude) > 180 ? from : middle.coordinate
            let angle = atan2(deltaLon * cos(from.latitude * .pi / 180), dy) * 180 / .pi
            return (position, angle)
        }
        return nil
    }

    private func endpoint(_ title: String, symbol: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.regularMaterial, in: .capsule)
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor, in: .circle)
                .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
                .accessibilityHidden(true)
        }
    }
}

private struct HikingRouteDetailElevation: View {
    let profile: [[HikingPublishedRoute.ElevationSample]]
    @State private var selection: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let runs = profile.filter { $0.count >= 2 }
            let heights = profile.joined().lazy.map(\.altitudeM)
            if let min = heights.min(), let max = heights.max() {
                Text("最低 \(meters(min)) · 最高 \(meters(max))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !runs.isEmpty {
                let floor = (heights.min() ?? 0) - 5
                let end = runs.compactMap { $0.last?.distanceM }.max() ?? 0
                let chosen = selection.flatMap { x in
                    runs.joined().min { abs($0.distanceM / 1000 - x) < abs($1.distanceM / 1000 - x) }
                }
                Chart {
                    ForEach(Array(runs.enumerated()), id: \.offset) { index, run in
                        ForEach(Array(run.enumerated()), id: \.offset) { _, sample in
                            AreaMark(x: .value("里程", sample.distanceM / 1_000),
                                     yStart: .value("基线", floor), yEnd: .value("海拔", sample.altitudeM),
                                     series: .value("轨迹段", index))
                                .foregroundStyle(LinearGradient(colors: [HikingDiscoveryStyle.forest.opacity(0.55), .clear],
                                                                startPoint: .top, endPoint: .bottom))
                            LineMark(x: .value("里程", sample.distanceM / 1_000),
                                     y: .value("海拔", sample.altitudeM),
                                     series: .value("轨迹段", index))
                                .foregroundStyle(HikingDiscoveryStyle.forest)
                                .lineStyle(.init(lineWidth: 2))
                        }
                    }
                    if let chosen {
                        RuleMark(x: .value("里程", chosen.distanceM / 1000))
                            .foregroundStyle(HikingDiscoveryStyle.forest)
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                Text(String(format: "%.1f km · %.0f m", chosen.distanceM / 1000, chosen.altitudeM))
                                    .font(.caption.bold())
                            }
                        PointMark(x: .value("里程", chosen.distanceM / 1000), y: .value("海拔", chosen.altitudeM))
                            .foregroundStyle(HikingDiscoveryStyle.forest)
                    }
                }
                .chartXSelection(value: $selection)
                .chartXScale(domain: 0...max(0.001, end / 1000))
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxisLabel("km")
                .chartYAxisLabel("m")
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 154)
                .accessibilityLabel("线路海拔剖面")
            } else {
                Text(profile.isEmpty ? "暂无海拔数据" : "海拔样本不足，暂无法绘制")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func meters(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + " m"
    }
}

private struct HikingRouteDetailRow<Trailing: View>: View {
    let title: String
    let detail: String
    let symbol: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.body)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.vertical, 7)
        .frame(minHeight: 52)
    }
}

private var rowDivider: some View {
    Divider().padding(.leading, 35)
}

private func isClosed(_ first: CLLocationCoordinate2D, _ last: CLLocationCoordinate2D) -> Bool {
    CLLocation(latitude: first.latitude, longitude: first.longitude)
        .distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude)) <= 8
}

private extension Text {
    func hikingRouteSectionTitle() -> some View {
        font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
    }
}
