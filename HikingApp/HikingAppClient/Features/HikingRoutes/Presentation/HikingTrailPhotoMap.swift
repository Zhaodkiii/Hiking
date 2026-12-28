import SwiftUI
import MapKit

/// A route-level photo is not necessarily geotagged. Only a waypoint supplies a pin.
struct TrailPhotoStop: Identifiable {
    typealias Point = HikingOfflineWaypoints.Waypoint
    let photo: Point.Photo
    let point: Point?
    let altitude: Double?
    var id: UUID { photo.fileId }
    var name: String { point?.name ?? L10n.ui("沿途照片") }
    var coordinate: CLLocationCoordinate2D? { point?.location.map(HikingCoordinates.mapPoint) }

    static func album(_ route: HikingPublishedRoute) -> [Self] {
        var seen = Set<UUID>()
        var result: [Self] = []
        for point in HikingRoutePublicContent.ordered(route.waypoints ?? []) where !point.photos.isEmpty {
            let altitude = point.distanceFromStartM.flatMap { distance -> Double? in
                for run in route.elevationProfile ?? [] {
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

struct TrailPhotoSection: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let album: [TrailPhotoStop]

    var body: some View {
        NavigationLink {
            HikingTrailPhotoMap(api: api, route: route, album: album, start: 0)
        } label: {
            HStack {
                Text(L10n.ui("沿途")).font(.title2.bold()).foregroundStyle(.primary)
                Spacer()
                Text(L10n.ui("全部 {1} 张", "\(album.count)"))
                Image(systemName: "chevron.right").font(.caption)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("hikingRoute.scenery")
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(Array(album.enumerated()), id: \.element.id) { index, stop in
                    NavigationLink {
                        HikingTrailPhotoMap(api: api, route: route, album: album, start: index)
                    } label: {
                        GeometryReader { proxy in
                            HikingRoutePublicThumbnail(api: api, route: route, fileID: stop.photo.thumbnailFileId,
                                width: proxy.size.width, height: proxy.size.height)
                            .overlay {
                                LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .center, endPoint: .bottom)
                            }
                            .overlay(alignment: .bottomLeading) {
                                Text([stop.point?.mileage, stop.name].compactMap { $0 }.joined(separator: "  "))
                                    .font(.subheadline.bold()).foregroundStyle(.white).lineLimit(2).padding(12)
                            }
                        }.frame(height: 145).containerRelativeFrame(.horizontal) { w, _ in w * 0.78 }
                            .clipShape(.rect(cornerRadius: 16))
                    }.buttonStyle(.plain).accessibilityIdentifier("hikingRoute.photo.\(index)")
                }
            }.scrollTargetLayout()
        }.scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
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
