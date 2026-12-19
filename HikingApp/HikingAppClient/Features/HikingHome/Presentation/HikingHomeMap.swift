import MapKit
import SwiftUI

struct HikingHomeMapLocation {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

struct HikingHomeMap: View {
    let groups: [HomeExploreGroup]
    @Binding var layer: HomeLayer
    @Binding var area: MKMapRect?
    @Binding var selection: String?
    let account: () -> Void
    let controlsInset: CGFloat
    let locationTarget: HikingHomeMapLocation?
    // Keep MapKit's fitting rectangle stable across drawer stops. Only
    // overlay controls follow the drawer, so automatic framing stays put.
    private let overviewInset: CGFloat = 144
    @State private var camera = MapCameraPosition.automatic
    @State private var overview: MapCameraPosition = .automatic
    @State private var mapWidth: CGFloat = 0
    @State private var visibleWidth: Double = 0
    @State private var fittingCluster = false
    @State private var satellite = false
    @Namespace private var scope

    var body: some View {
        Map(position: $camera, scope: scope) {
            UserAnnotation()
            if let focused {
                ForEach(Array(focused.routes.enumerated()), id: \.element.id) { index, route in
                    let color = focused.routes.count == 1 ? Color.green : HikingTrailPalette.color(at: index)
                    let lines = HikingCoordinates.project(route.geometry?.lines ?? [])
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        MapPolyline(coordinates: line).stroke(.white, lineWidth: 7)
                        MapPolyline(coordinates: line).stroke(color, lineWidth: 4)
                    }
                    if let start = lines.first?.first {
                        Annotation(route.title, coordinate: start, anchor: .bottom) {
                            Button(route.homeMapLabel) { selection = route.id }
                                .font(.caption.bold()).padding(7).background(color, in: Capsule())
                                .foregroundStyle(.white).shadow(radius: 2)
                        }.annotationTitles(.hidden)
                    }
                    if focused.routes.count == 1, let end = lines.last?.last, let start = lines.first?.first,
                       MKMapPoint(start).distance(to: MKMapPoint(end)) > 20 {
                        Annotation("终点", coordinate: end, anchor: .bottom) {
                            Image(systemName: "flag.checkered").padding(5).background(.background, in: Circle())
                        }.annotationTitles(.hidden)
                    }
                }
                if focused.routes.isEmpty, let coordinate = focused.coordinate {
                    Marker(focused.label, systemImage: "tree.fill", coordinate: coordinate).tint(.green)
                }
            } else {
                ForEach(clusters) { cluster in
                    Annotation(cluster.groups[0].label, coordinate: cluster.coordinate, anchor: .bottom) {
                        markerButton(cluster)
                    }.annotationTitles(.hidden)
                }
            }
        }
        .onTapGesture { if selection != nil { selection = nil } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mapWidth = $0 }
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleWidth = context.rect.width
            guard camera.positionedByUser || fittingCluster, selection == nil else { return }
            fittingCluster = false
            area = context.rect
        }
        .onChange(of: area == nil) { _, cleared in
            if cleared && selection == nil { camera = .automatic }
        }
        .onChange(of: locationTarget?.id) {
            guard let locationTarget else { return }
            let region = MKCoordinateRegion(center: HikingCoordinates.display(locationTarget.coordinate),
                                            latitudinalMeters: 8_000, longitudinalMeters: 8_000)
            overview = .region(region)
            selection = nil
            fittingCluster = true
            camera = overview
        }
        .onChange(of: selection) { old, id in
            guard let focused else {
                camera = overview
                return
            }
            if old == nil { overview = camera }
            var points = focused.routes.flatMap { HikingCoordinates.project($0.geometry?.lines ?? []).flatMap { $0 } }
            if points.isEmpty, let coordinate = focused.coordinate { points = [coordinate] }
            fit(points)
        }
        .buttonStyle(.plain)
        .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted))
        .mapControls { MapScaleView() }
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 80).allowsHitTesting(false) }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: selection == nil ? overviewInset : controlsInset).allowsHitTesting(false) }
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .top) {
            HStack {
                Button("账户", systemImage: "person.crop.circle", action: account)
                    .accessibilityIdentifier("hiking.home.account")
                Spacer()
                Menu {
                    Picker("显示内容", selection: $layer) {
                        ForEach(HomeLayer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("底图", selection: $satellite) {
                        Text("标准地图").tag(false)
                        Text("卫星地图").tag(true)
                    }
                    Button("显示全部标记", systemImage: "viewfinder") { overview = .automatic; selection = nil; area = nil; camera = .automatic }
                } label: { Label("图层", systemImage: "square.2.layers.3d") }
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.glass).controlSize(.large)
            .buttonBorderShape(.circle).padding(.horizontal, 16).padding(.top, 8)
        }
        .overlay(alignment: .bottomTrailing) {
            if selection == nil {
                MapUserLocationButton(scope: scope)
                    .padding(.trailing, 16).padding(.bottom, controlsInset + 16)
            }
        }
        .mapScope(scope)
    }

    private var focused: HomeExploreGroup? {
        guard let selection else { return nil }
        if let group = groups.first(where: { $0.id == selection }) { return group }
        guard let route = groups.lazy.flatMap(\.routes).first(where: { $0.id == selection }) else { return nil }
        return HomeExploreGroup(place: nil, routes: [route])
    }

    private var clusters: [HomeMapCluster] {
        HomeMapCluster.make(groups, scale: visibleWidth / max(1, mapWidth))
    }

    private func fit(_ coordinates: [CLLocationCoordinate2D]) {
        let rect = coordinates.reduce(MKMapRect.null) { bounds, coordinate in
            bounds.union(MKMapRect(origin: MKMapPoint(coordinate), size: .init(width: 1, height: 1)))
        }
        guard !rect.isNull else { return }
        let padding = max(fittingCluster ? 250 : 2500, max(rect.width, rect.height) * 0.2)
        camera = .rect(rect.insetBy(dx: -padding, dy: -padding))
    }

    @ViewBuilder private func markerButton(_ cluster: HomeMapCluster) -> some View {
        let group = cluster.groups[0]
        let many = cluster.groups.count > 1
        let points = cluster.groups.compactMap(\.coordinate)
        let badge = HStack(spacing: 4) {
            if many || group.place != nil {
                Image(systemName: many ? "square.stack.3d.up.fill" : "mountain.2.fill")
                    .font(.caption2).foregroundStyle(.white)
                    .frame(width: 21, height: 21).background(HikingHomeColor.pine, in: Circle())
            }
            Text(many ? "\(cluster.groups.count) 处" : group.label)
                .font(.caption.bold()).lineLimit(1).frame(maxWidth: 136).fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(.black).padding(.vertical, 5).padding(.horizontal, 8)
        .background(.white, in: Capsule()).shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        .frame(minHeight: 44).contentShape(.rect)
        if many && points.allSatisfy({ MKMapPoint($0).distance(to: MKMapPoint(cluster.coordinate)) < 600 }) {
            Menu {
                ForEach(cluster.groups) { entry in
                    Button(entry.place?.name ?? entry.routes.first?.title ?? entry.label) { selection = layer == .places ? entry.id : entry.target }
                }
            } label: { badge }
        } else {
            Button {
                if many {
                    fittingCluster = true
                    fit(points)
                } else {
                    selection = layer == .places ? group.id : group.target
                }
            } label: { badge }
        }
    }
}
