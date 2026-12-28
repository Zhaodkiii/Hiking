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
    private let inset: CGFloat = 18
    private var lines: [[CLLocationCoordinate2D]] { (route.geometry?.lines ?? []).filter { $0.count >= 2 } }

    func overview(hasHeader: Bool, invite: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(route.detailTitle).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text(route.isEstimatedDifficulty ? L10n.ui("预估") + route.difficultyTitle : route.difficultyTitle)
                            .font(.caption.bold()).foregroundStyle(HikingDiscoveryStyle.forest)
                            .padding(.horizontal, 10).padding(.vertical, 5).background(HikingDiscoveryStyle.muted, in: .capsule)
                    }
                    let subtitle = [route.destinationName, routeTypeTitle].compactMap { $0 }.joined(separator: " · ")
                    if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                if hasHeader {
                    Button(action: invite) { Label(L10n.ui("约伴"), systemImage: "plus").font(.headline) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        .accessibilityIdentifier("hikingRoute.invite")
                }
            }
            HikingRouteDetailMetrics(route: route)
            if route.needsFieldVerification {
                Label(L10n.ui("线路尚未实地核验"), systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemBackground), in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .padding(.top, hasHeader ? -18 : 0)
    }

    var track: some View {
        HikingRouteDetailTrackSection(route: route, api: api,
                                      lines: lines)
            .padding(.horizontal, 14)
    }

    var traffic: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.ui("如何到达"))
                .hikingRouteSectionTitle()
                .padding(.bottom, 7)
            if let start = lines.first?.first, let end = lines.last?.last {
                let center = HikingCoordinates.mapPoint(start)
                let camera = MapCameraPosition.region(MKCoordinateRegion(center: center, latitudinalMeters: 1150, longitudinalMeters: 1150))
                Map(initialPosition: camera, interactionModes: []) {
                    Marker(L10n.ui("起点"), coordinate: center).tint(HikingDiscoveryStyle.action)
                }
                .id(coordinateLabel(start))
                .frame(height: 210).clipShape(.rect(cornerRadius: 18))
                .overlay(alignment: .topTrailing) {
                    NavigationLink {
                        Map(initialPosition: camera) {
                            Marker(L10n.ui("起点"), coordinate: center).tint(HikingDiscoveryStyle.action)
                        }.navigationTitle(L10n.ui("线路起点")).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .frame(width: 44, height: 44).background(.regularMaterial, in: .circle)
                    }.accessibilityLabel(L10n.ui("展开起点地图")).padding(8)
                }.padding(.vertical, 8)
                HikingRouteDetailRow(title: isClosed(start, end) ? (route.coverage == "complete" ? L10n.ui("起点与终点") : L10n.ui("轨迹起终点")) : L10n.ui("起点"),
                                     detail: coordinateLabel(start), symbol: "location.circle") {
                    Button {
                        UIPasteboard.general.string = String(format: "%.5f, %.5f", start.latitude, start.longitude)
                    } label: {
                        Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
                    }.accessibilityLabel(L10n.ui("复制起点坐标"))
                }
                if !isClosed(start, end) {
                    rowDivider
                    HikingRouteDetailRow(title: route.coverage == "complete" ? L10n.ui("终点") : L10n.ui("已记录轨迹终点"),
                                         detail: coordinateLabel(end), symbol: "flag") { EmptyView() }
                }
            } else {
                HikingRouteDetailRow(title: L10n.ui("起终点"), detail: L10n.ui("暂无坐标"), symbol: "location.circle") { EmptyView() }
            }
            rowDivider
            let title = route.routeType == "point_to_point" ? L10n.ui("公交、停车与返程") : L10n.ui("公交与停车")
            HikingRouteDetailRow(title: title, detail: L10n.ui("暂无已核实的交通信息"), symbol: "bus") { EmptyView() }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 18)
    }

    var preparation: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.ui("行前须知")).hikingRouteSectionTitle().padding(.bottom, 12)
            let water = waypointNames(for: ["water"])
            Label {
                Text(water == nil ? L10n.ui("路况、补水及下撤点尚未核实。出发前请确认实际情况。") : L10n.ui("路况及下撤点尚未核实。出发前请确认实际情况。"))
                    .font(.subheadline).lineSpacing(3)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.orange)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.09), in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.orange.opacity(0.32)) }
            if let hazards = waypointNames(for: ["hazard", "danger"]) {
                HikingRouteDetailRow(title: L10n.ui("风险提示"), detail: L10n.ui("线路点位：{1}", "\(hazards)"),
                                     symbol: "exclamationmark.triangle") { EmptyView() }
                rowDivider
            }
            if let water {
                HikingRouteDetailRow(title: L10n.ui("补水"), detail: L10n.ui("线路点位：{1}", "\(water)"), symbol: "drop") { EmptyView() }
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
        place.name = L10n.ui("{1} 起点", route.title)
        place.openInMaps()
    }

    private func waypointNames(for categories: Set<String>) -> String? {
        let names = (route.waypoints ?? [])
            .filter { categories.contains($0.category) }
            .map(\.name)
        return names.isEmpty ? nil : names.joined(separator: L10n.usesChinese ? "、" : ", ")
    }

    private var routeTypeTitle: String? {
        switch route.routeType {
        case "loop": L10n.ui("环线")
        case "out_and_back": L10n.ui("往返")
        case "point_to_point": L10n.ui("穿越")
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
        LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicType.isAccessibilitySize ? 245 : 96), spacing: 12)],
                  alignment: .leading, spacing: 14) {
            distance
            climb
            duration
        }
    }

    private var distance: some View {
        metric(L10n.ui("全程"), value: route.distanceM.isFinite ? (route.distanceM / 1_000)
            .formatted(.number.precision(.fractionLength(1))) : nil, unit: "km")
    }

    private var climb: some View {
        metric(L10n.ui("爬升"), value: route.ascentM.map {
            $0.formatted(.number.precision(.fractionLength(0)))
        }, unit: "m")
    }

    private var duration: some View {
        let time = route.estimatedDurationS.map {
            Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated,
                                                  maximumUnitCount: 2))
        }
        return metric(L10n.ui("参考用时"), value: time)
    }

    private func metric(_ title: String, value: String?, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "—")
                    .font(.title2.weight(.bold).monospacedDigit()).minimumScaleFactor(0.65)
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
        .accessibilityValue(value == nil ? L10n.ui("暂无数据") : [value, unit].compactMap { $0 }.joined(separator: " "))
    }
}

private struct HikingRouteDetailTrackSection: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    let lines: [[CLLocationCoordinate2D]]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !lines.isEmpty {
                map(interactive: false)
                    .id(route.geometryObject == nil)
                    .allowsHitTesting(false)
                    .frame(height: 236).clipShape(.rect(cornerRadius: 20))
                    .overlay(alignment: .bottomTrailing) { mapButton.padding(10) }
            } else {
                Label(L10n.ui("暂无可显示的轨迹"), systemImage: "map").foregroundStyle(.secondary)
            }
            HikingRouteDetailElevation(profile: route.elevationProfile ?? [])
            HikingRoutePublicContent(route: route, api: api)
            if let description = route.displayDescription?.replacingOccurrences(of: "开发样本。", with: "").trimmingCharacters(in: .whitespacesAndNewlines),
               !description.isEmpty {
                DisclosureGroup(L10n.ui("线路说明")) { Text(description).frame(maxWidth: .infinity, alignment: .leading) }
                    .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private var mapButton: some View {
        if !lines.isEmpty {
            NavigationLink {
                map(interactive: true)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(L10n.ui("线路轨迹"))
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").bold()
                    .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    .accessibilityLabel(L10n.ui("查看地图"))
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
            return hasPhotos ? L10n.ui("{1} 张照片", "\(photos.count)") : L10n.ui("{1} 个标记", "\(points.count)")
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
                        .stroke(HikingDiscoveryStyle.forest, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }
            if let direction {
                Annotation(L10n.ui("行进方向"), coordinate: direction.coordinate, anchor: .center) {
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
                let title = closes ? (isPartial ? L10n.ui("轨迹起终点") : L10n.ui("起终点")) : L10n.ui("起点")
                Annotation(title, coordinate: start, anchor: .bottom) {
                    endpoint(title, symbol: "location.fill")
                }
                .annotationTitles(.hidden)
            }
            if let end, !closes {
                let title = isPartial ? L10n.ui("轨迹终点") : L10n.ui("终点")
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
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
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
                    Button(L10n.ui("关闭"), systemImage: "xmark") { selectedGroup = nil }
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
            if !runs.isEmpty {
                let floor = (heights.min() ?? 0) - 5
                let end = runs.compactMap { $0.last?.distanceM }.max() ?? 0
                let chosen = selection.flatMap { x in
                    runs.joined().min { abs($0.distanceM / 1000 - x) < abs($1.distanceM / 1000 - x) }
                } ?? runs.joined().max { $0.altitudeM < $1.altitudeM }
                Chart {
                    ForEach(Array(runs.enumerated()), id: \.offset) { index, run in
                        ForEach(Array(run.enumerated()), id: \.offset) { _, sample in
                            AreaMark(x: .value(L10n.ui("里程"), sample.distanceM / 1_000),
                                     yStart: .value(L10n.ui("基线"), floor), yEnd: .value(L10n.ui("海拔"), sample.altitudeM),
                                     series: .value(L10n.ui("轨迹段"), index))
                                .foregroundStyle(LinearGradient(colors: [HikingDiscoveryStyle.forest.opacity(0.55), .clear],
                                                                startPoint: .top, endPoint: .bottom))
                            LineMark(x: .value(L10n.ui("里程"), sample.distanceM / 1_000),
                                     y: .value(L10n.ui("海拔"), sample.altitudeM),
                                     series: .value(L10n.ui("轨迹段"), index))
                                .foregroundStyle(HikingDiscoveryStyle.forest)
                                .lineStyle(.init(lineWidth: 2))
                        }
                    }
                    if let chosen {
                        RuleMark(x: .value(L10n.ui("里程"), chosen.distanceM / 1000))
                            .foregroundStyle(HikingDiscoveryStyle.forest)
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                Text(String(format: "%.1f km · %.0f m", chosen.distanceM / 1000, chosen.altitudeM))
                                    .font(.caption.bold())
                            }
                        PointMark(x: .value(L10n.ui("里程"), chosen.distanceM / 1000), y: .value(L10n.ui("海拔"), chosen.altitudeM))
                            .foregroundStyle(HikingDiscoveryStyle.forest)
                    }
                }
                .chartXSelection(value: $selection)
                .chartXScale(domain: 0...max(0.001, end / 1000))
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxisLabel("km")
                .chartYAxis(.hidden)
                .frame(height: 110).padding(.top, 16)
                .accessibilityLabel(L10n.ui("线路海拔剖面"))
            } else {
                Text(profile.isEmpty ? L10n.ui("暂无海拔数据") : L10n.ui("海拔样本不足，暂无法绘制"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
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
