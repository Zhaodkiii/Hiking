import SwiftUI
import MapKit

extension HikingPublishedRoute {
    func altitude(atMileage distance: Double?) -> Double? {
        guard let distance, distance.isFinite, distance >= 0 else { return nil }
        for run in elevationProfile ?? [] {
            guard let low = run.first, let high = run.last,
                  distance >= low.distanceM, distance <= high.distanceM else { continue }
            guard let upper = run.firstIndex(where: { $0.distanceM >= distance }) else { continue }
            let b = run[upper]
            if upper == 0 || b.distanceM == distance { return b.altitudeM }
            let a = run[upper - 1]
            let fraction = (distance - a.distanceM) / (b.distanceM - a.distanceM)
            return a.altitudeM + fraction * (b.altitudeM - a.altitudeM)
        }
        return nil
    }
}

/// A route-level photo is not necessarily geotagged. Only a waypoint supplies a pin.
struct TrailPhotoStop: Identifiable {
    typealias Point = HikingOfflineWaypoints.Waypoint
    let photo: Point.Photo
    let point: Point?
    let altitude: Double?
    var id: UUID { photo.fileId }
    var name: String { point.map(TrailHighlight.title) ?? L10n.ui("沿途照片") }
    var coordinate: CLLocationCoordinate2D? { point?.location.map(HikingCoordinates.mapPoint) }

    static func album(_ route: HikingPublishedRoute) -> [Self] {
        var seen = Set<UUID>()
        var result: [Self] = []
        for point in HikingRoutePublicContent.ordered(route.waypoints ?? []) where !point.photos.isEmpty {
            let altitude = route.altitude(atMileage: point.distanceFromStartM)
            for photo in point.photos.sorted(by: { ($0.sortOrder ?? .max) < ($1.sortOrder ?? .max) })
            where seen.insert(photo.fileId).inserted {
                result.append(Self(photo: photo, point: point, altitude: altitude))
            }
        }
        for photo in route.publicAlbum where seen.insert(photo.fileId).inserted {
            result.append(Self(photo: photo, point: nil, altitude: nil))
        }
        return result
    }
}

struct TrailHighlight: Identifiable {
    typealias Point = TrailPhotoStop.Point
    enum ID: Hashable { case waypoint(UUID), photo(UUID) }
    let id: ID
    let point: Point?
    let index: Int?
    let count: Int
    let altitude: Double?

    static func make(_ route: HikingPublishedRoute, album: [TrailPhotoStop]) -> [Self] {
        let grouped = Dictionary(grouping: album.indices, by: { album[$0].point?.id })
        var items = HikingRoutePublicContent.ordered(route.waypoints ?? []).map { point in
            let indices = grouped[point.id] ?? []
            return Self(id: .waypoint(point.id), point: point, index: indices.first, count: indices.count,
                        altitude: route.altitude(atMileage: point.distanceFromStartM))
        }
        for i in grouped[nil] ?? [] {
            items.append(Self(id: .photo(album[i].id), point: nil, index: i, count: 1, altitude: nil))
        }
        return items
    }

    static func title(_ point: Point) -> String {
        let text = point.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !["", "标注点", "标记点", "地点照片"].contains(text) { return text }
        switch point.category {
        case "start": return L10n.ui("起点")
        case "end": return L10n.ui("终点")
        case "water": return L10n.ui("水源")
        case "hazard", "danger": return L10n.ui("风险")
        default: return point.photos.isEmpty ? L10n.ui("沿途地点") : L10n.ui("沿途照片")
        }
    }

    var name: String { point.map(Self.title) ?? L10n.ui("沿途照片") }
    var detail: String {
        [point?.mileage, altitude.map { L10n.ui("海拔") + String(format: " %.0f m", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var symbol: String {
        switch point?.category {
        case "water": "drop.fill"
        case "hazard", "danger": "exclamationmark.triangle.fill"
        case "start": "flag.fill"
        case "end": "flag.checkered"
        case "camp", "campsite": "tent.fill"
        default: "mappin"
        }
    }

    var tint: Color {
        switch point?.category {
        case "water": .blue
        case "hazard", "danger": .orange
        default: HikingDiscoveryStyle.forest
        }
    }
}

private struct HighlightCover: View {
    let item: TrailHighlight
    let route: HikingPublishedRoute
    let api: DestinationAPI
    let album: [TrailPhotoStop]
    let links: TrailPhotoLinks
    var compact = false
    var active = true
    var scrolling = false
    var flashID: UUID?
    var display: (TrailPhotoStop, UIImage) -> Void = { _, _ in }

    var body: some View {
        GeometryReader { proxy in
            if let i = item.index {
                let stop = album[i]
                HikingRoutePublicThumbnail(api: api, route: route, fileID: stop.photo.thumbnailFileId,
                    width: proxy.size.width, height: proxy.size.height,
                    trail: TrailPhotoRequest(links: links, batch: TrailPhotoLinks.batch(album, at: i),
                        inWindow: active, deferMiss: scrolling, selected: flashID == stop.id) { image in
                            display(stop, image)
                        })
                    .overlay(alignment: .topTrailing) {
                        if item.count > 1 {
                            Label(String(item.count), systemImage: "square.on.square")
                                .font(compact ? .caption2.bold() : .caption.bold())
                                .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule()).padding(compact ? 3 : 8)
                        }
                    }
            } else {
                ZStack {
                    item.tint.opacity(0.10)
                    VStack(spacing: 10) {
                        Image(systemName: item.symbol).font(compact ? .title2 : .largeTitle)
                        if !compact { Text(item.name).font(.headline).lineLimit(2) }
                    }.foregroundStyle(item.tint)
                }
            }
        }.clipShape(.rect(cornerRadius: compact ? 12 : 16))
    }
}

private struct HighlightTimeline: View {
    enum Filter: CaseIterable {
        case all, photos, water, hazards
        var title: String {
            switch self {
            case .all: L10n.ui("全部")
            case .photos: L10n.ui("照片")
            case .water: L10n.ui("水源")
            case .hazards: L10n.ui("风险")
            }
        }
        func matches(_ item: TrailHighlight) -> Bool {
            switch self {
            case .all: true
            case .photos: item.index != nil
            case .water: item.point?.category == "water"
            case .hazards: ["hazard", "danger"].contains(item.point?.category ?? "")
            }
        }
    }
    let route: HikingPublishedRoute
    let api: DestinationAPI
    let album: [TrailPhotoStop]
    let highlights: [TrailHighlight]
    let links: TrailPhotoLinks
    @State private var filter = Filter.all
    @State private var selected: TrailPhotoStop.Point?

    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(Filter.allCases, id: \.self) { option in
                        if highlights.contains(where: option.matches) {
                            Button { filter = option } label: {
                                Text(option.title + (option == .all ? " " + String(highlights.count) : ""))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(filter == option ? Color.white : .primary)
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .background(filter == option ? HikingDiscoveryStyle.forest : Color(uiColor: .secondarySystemBackground), in: Capsule())
                                    .frame(minHeight: 44)
                            }.accessibilityAddTraits(filter == option ? .isSelected : [])
                        }
                    }
                }.padding(.horizontal, 18)
            }.scrollIndicators(.hidden)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(highlights.filter(filter.matches)) { item in
                        if let point = item.point {
                            Button { selected = point } label: { row(item) }.buttonStyle(.plain)
                        } else if let index = item.index {
                            NavigationLink {
                                HikingTrailPhotoMap(api: api, route: route, album: album, start: index)
                            } label: { row(item) }.buttonStyle(.plain)
                        }
                    }
                }.padding(.horizontal, 18)
            }.id(filter)
        }
        .navigationTitle(L10n.ui("沿途看点")).navigationBarTitleDisplayMode(.inline)
        .modifier(TrailPointSheet(route: route, api: api, selected: $selected))
    }

    private func row(_ item: TrailHighlight) -> some View {
        HStack(spacing: 14) {
            Rectangle().fill(HikingDiscoveryStyle.forest.opacity(0.22)).frame(width: 2)
                .overlay { Circle().fill(.background).strokeBorder(HikingDiscoveryStyle.forest, lineWidth: 2).frame(width: 10, height: 10) }
                .padding(.horizontal, 4)
            HighlightCover(item: item, route: route, api: api, album: album, links: links, compact: true)
                .frame(width: 68, height: 68).padding(.vertical, 12)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(.headline)
                if !item.detail.isEmpty { Text(item.detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }
}

struct TrailPhotoSection: View {
    @State private var scrolling = false
    @State private var flashID: UUID?
    @State private var current = 0
    @State private var links = TrailPhotoLinks()
    @State private var candidate: UUID?
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let album: [TrailPhotoStop]
    let highlights: [TrailHighlight]
    var cursor: RouteDetailCursor? = nil
    @State private var selected: TrailPhotoStop.Point?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L10n.ui("沿途看点")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                NavigationLink {
                    HighlightTimeline(route: route, api: api, album: album, highlights: highlights, links: links)
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.ui("全部") + " " + String(highlights.count))
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.frame(minHeight: 44)
                }.accessibilityIdentifier("hikingRoute.scenery")
            }
            carousel
            if highlights.indices.contains(current), let point = highlights[current].point {
                let item = highlights[current]
                Button { selected = point } label: {
                    HStack(spacing: 10) {
                        Text(item.name).font(.headline).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("route.marker.\(point.id)")
            }
        }
        .modifier(TrailPointSheet(route: route, api: api, selected: $selected))
    }

    private func cover(_ item: TrailHighlight, at index: Int) -> some View {
        HighlightCover(item: item, route: route, api: api, album: album, links: links,
                       active: abs(current - index) <= 1, scrolling: scrolling, flashID: flashID) { stop, image in
            guard flashID == stop.id, stop.coordinate != nil else { return }
            cursor?.photo = (stop, image)
        }.frame(height: 145).containerRelativeFrame(.horizontal) { w, _ in w * 0.82 }
            .accessibilityLabel(item.name)
    }

    private var carousel: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(Array(highlights.enumerated()), id: \.element.id) { index, item in
                    if let photo = item.index {
                        NavigationLink {
                            HikingTrailPhotoMap(api: api, route: route, album: album, start: photo)
                        } label: { cover(item, at: index) }
                        .buttonStyle(.plain).accessibilityIdentifier("hikingRoute.photo.\(photo)")
                    } else if let point = item.point {
                        Button { selected = point } label: { cover(item, at: index) }.buttonStyle(.plain)
                    }
                }
            }.scrollTargetLayout()
        }.scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
        .onScrollPhaseChange { _, phase in scrolling = phase != .idle }
        .onScrollGeometryChange(for: Int.self) { geometry in
            let step = geometry.containerSize.width * 0.82 + 10
            let offset = geometry.contentOffset.x + geometry.contentInsets.leading
            return min(highlights.count - 1, max(0, Int((offset / step).rounded())))
        } action: { _, index in
            guard highlights.indices.contains(index) else { return }
            current = index
            guard scrolling, let cursor else { return }
            flashID = nil
            withAnimation(.easeOut(duration: 0.09)) { cursor.photo = nil }
            let stop = highlights[index].index.map { album[$0] }
            candidate = stop?.coordinate == nil ? nil : stop?.id
        }
        .task(id: candidate) {
            guard let candidate else { return }
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard !Task.isCancelled else { return }
            flashID = candidate
        }
        .task(id: cursor?.photo?.stop.id) {
            guard let cursor, let id = cursor.photo?.stop.id else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard cursor.photo?.stop.id == id else { return }
            withAnimation(.easeOut(duration: 0.18)) { cursor.photo = nil }
            flashID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { _ in
            if route.blockedForImageRead(api) { cursor?.photo = nil; flashID = nil }
        }
        .onDisappear { cursor?.photo = nil; flashID = nil; candidate = nil }
    }
}

struct HikingTrailPhotoMap: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let album: [TrailPhotoStop]
    private let lines: [[CLLocationCoordinate2D]]
    private let bounds: MKMapRect?
    @State private var camera: MapCameraPosition
    @State private var index: Int
    @ScaledMetric(relativeTo: .body) private var captionHeight: CGFloat = 65
    @State private var grid = false
    @State private var selection: TrailPhotoStop.Point.Photo?
    @State private var visible: MKMapRect?
    @Namespace private var transition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    init(api: DestinationAPI, route: HikingPublishedRoute, album: [TrailPhotoStop], start: Int) {
        self.api = api
        self.route = route
        self.album = album
        let path = HikingCoordinates.project(route.geometry?.lines ?? [])
        lines = path
        let rect = RouteCardCamera.bounds(path + [album.compactMap(\.coordinate)])
        bounds = rect
        _camera = State(initialValue: rect.map { .rect($0) } ?? .automatic)
        _index = State(initialValue: start)
    }

    private struct Pin: Identifiable {
        var id: Int
        let location: CLLocationCoordinate2D
        var count = 1
    }

    // Choose the selected photo first so overlapping markers never conceal it.
    private func pins(width: CGFloat) -> [Pin] {
        let scale = (visible ?? bounds)?.width ?? 1
        let radius = scale * 60 / max(width, 1)
        var groups: [Pin] = []
        let order = [index] + album.indices.filter { $0 != index }
        for i in order {
            guard let c = album[i].coordinate else { continue }
            let p = MKMapPoint(c)
            if let visible, !visible.insetBy(dx: -radius, dy: -radius).contains(p) { continue }
            if let j = groups.firstIndex(where: {
                let other = MKMapPoint($0.location)
                return hypot(p.x - other.x, p.y - other.y) < radius
            }) {
                groups[j].count += 1
            } else {
                groups.append(Pin(id: i, location: c))
            }
        }
        return groups
    }

    var body: some View {
        Group {
            if route.blockedForImageRead(api) {
                ContentUnavailableView(L10n.ui("线路已不可访问"), systemImage: "lock")
            } else if bounds == nil {
                ScrollView { gridView }
            } else {
                GeometryReader { proxy in
                    map(pins(width: proxy.size.width))
                        .safeAreaInset(edge: .bottom, spacing: 0) { carousel }
                }
            }
        }
        .navigationTitle(L10n.ui("沿途实景")).navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if bounds != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { grid = true } label: { Image(systemName: "square.grid.2x2") }
                        .accessibilityLabel(L10n.ui("全部照片")).accessibilityIdentifier("scenery.grid")
                }
            }
        }
        .sheet(isPresented: $grid) {
            NavigationStack {
                ScrollView { gridView }.navigationTitle(L10n.ui("全部照片")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button(L10n.ui("完成")) { grid = false } }
            }
        }
        .modifier(RoutePhotoPreview(api: api, route: route, photos: album.map(\.photo),
                                    title: route.title, photoTransition: transition, selection: $selection))
        .onChange(of: index) { _, value in
            guard album.indices.contains(value) else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                if let c = album[value].coordinate, let rect = visible ?? bounds {
                    let p = MKMapPoint(c)
                    camera = .rect(MKMapRect(x: p.x - rect.width/2, y: p.y - rect.height/2,
                                             width: rect.width, height: rect.height))
                } else { overview() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { note in
            guard let id = note.object as? UUID, id == UUID(uuidString: route.id) || id == UUID(uuidString: route.versionId) else { return }
            grid = false
            selection = nil
            dismiss()
        }
    }

    private func overview() {
        if let bounds { camera = .rect(bounds) }
    }

    private func map(_ pins: [Pin]) -> some View {
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            ForEach(lines.indices, id: \.self) { i in
                if lines[i].count > 1 {
                    MapPolyline(coordinates: lines[i]).stroke(.white, lineWidth: 8)
                    MapPolyline(coordinates: lines[i]).stroke(HikingDiscoveryStyle.forest, lineWidth: 5)
                }
            }
            if let start = lines.first?.first {
                Annotation(L10n.ui("起点"), coordinate: start) {
                    Circle().fill(HikingDiscoveryStyle.forest).stroke(.white, lineWidth: 2).frame(width: 15, height: 15)
                }
            }
            ForEach(pins) { pin in
                Annotation("", coordinate: pin.location, anchor: .bottom) {
                    marker(pin)
                }.annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .onEnd) { context in visible = context.rect }
    }

    private func marker(_ pin: Pin) -> some View {
        let active = index == pin.id
        let stop = album[pin.id]
        let size: CGFloat = active ? 76 : 54
        return Button {
            if active { selection = stop.photo } else { index = pin.id }
        } label: {
            VStack(spacing: 0) {
                HikingRoutePublicThumbnail(api: api, route: route, fileID: stop.photo.thumbnailFileId, width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(active ? HikingDiscoveryStyle.forest : .white, lineWidth: 4))
                    .overlay(alignment: .topTrailing) {
                        if pin.count > 1 {
                            Text("\(pin.count)").font(.caption.bold()).foregroundStyle(.white).padding(5)
                                .background(HikingDiscoveryStyle.forest, in: Capsule())
                        }
                    }
                if active, let mileage = stop.point?.mileage {
                    Text(mileage).font(.caption2.bold()).padding(4).foregroundStyle(.white)
                        .background(HikingDiscoveryStyle.forest, in: Capsule())
                }
                Image(systemName: "arrowtriangle.down.fill").font(.caption).foregroundStyle(.white)
            }.shadow(color: .black.opacity(0.2), radius: 3)
        }.buttonStyle(.plain).accessibilityLabel(stop.name).accessibilityIdentifier("scenery.pin.\(pin.id)")
    }

    private var gridView: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
            ForEach(Array(album.enumerated()), id: \.element.id) { i, stop in
                Button {
                    if bounds == nil { selection = stop.photo }
                    else { index = i; grid = false }
                } label: {
                    Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                        GeometryReader { proxy in
                            HikingRoutePublicThumbnail(api: api, route: route, fileID: stop.photo.thumbnailFileId,
                                width: proxy.size.width, height: proxy.size.height)
                        }
                    }.clipped()
                }.accessibilityLabel(L10n.ui("{1} 第{2}张", "\(stop.name)", "\(i+1)"))
            }
        }.padding(6)
    }

    private var carousel: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Button(action: overview) {
                Image(systemName: "viewfinder").bold().frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
            }.accessibilityLabel(L10n.ui("查看全线")).padding(.trailing, 16)
            TabView(selection: $index) {
                ForEach(Array(album.enumerated()), id: \.element.id) { i, stop in
                    Button { selection = stop.photo } label: {
                        card(stop, i: i)
                    }.buttonStyle(.plain)
                        .matchedTransitionSource(id: stop.photo.id, in: transition)
                        .padding(.horizontal, 14)
                        .tag(i)
                        .accessibilityIdentifier("scenery.card.\(i)")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 150 + captionHeight)
        }.padding(.bottom, 6)
    }

    private func card(_ stop: TrailPhotoStop, i: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.frame(height: 150).overlay {
                GeometryReader { proxy in
                    HikingRoutePublicThumbnail(api: api, route: route, fileID: stop.photo.thumbnailFileId,
                                               width: proxy.size.width, height: 150)
                }
            }.clipped().overlay(alignment: .topTrailing) {
                Text("\(i + 1) / \(album.count)").font(.subheadline.bold()).foregroundStyle(.white)
                    .padding(8).background(.black.opacity(0.55), in: Capsule()).padding(8)
            }
            HStack {
                VStack(alignment: .leading) {
                    Text(stop.name).font(.headline).lineLimit(1)
                    let info = [stop.point?.mileage, stop.altitude.map { String(format: L10n.ui("海拔 %.0f m"), $0) }]
                        .compactMap { $0 }.joined(separator: " · ")
                    Text(stop.coordinate == nil ? L10n.ui("照片无定位") : info).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }.padding(.horizontal, 14).padding(.bottom, 12)
        }.background(.background, in: .rect(cornerRadius: 20)).clipShape(.rect(cornerRadius: 20))
    }
}
