import MapKit
import SwiftUI

struct HikingHomeMap: View {
    let routes: [HikingPublishedRoute]
    @Binding var area: MKMapRect?
    @Binding var selection: String?
    let account: () -> Void
    let controlsInset: CGFloat
    // Keep MapKit's fitting rectangle stable across drawer stops. Only
    // overlay controls follow the drawer, so automatic framing stays put.
    private let overviewInset: CGFloat = 144
    @State private var camera = MapCameraPosition.automatic
    @State private var overview: MapCameraPosition = .automatic
    @State private var mapWidth: CGFloat = 0
    @State private var visibleWidth: Double = 0
    @State private var satellite = false
    @Namespace private var scope

    var body: some View {
        Map(position: $camera, scope: scope) {
            UserAnnotation()
            if let route = routes.first(where: { $0.id == selection }) {
                ForEach(Array(HikingCoordinates.project(route.geometry?.lines ?? []).enumerated()), id: \.offset) { _, line in
                    MapPolyline(coordinates: line).stroke(.white, lineWidth: 7)
                    MapPolyline(coordinates: line).stroke(.green, lineWidth: 4)
                }
            }
            ForEach(markers) { marker in
                Annotation(marker.route.title, coordinate: marker.coordinate, anchor: .bottom) {
                    markerButton(marker)
                }.annotationTitles(.hidden)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mapWidth = $0 }
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleWidth = context.rect.width
            guard camera.positionedByUser, selection == nil else { return }
            area = context.rect
        }
        .onChange(of: area == nil) { _, cleared in
            if cleared && selection == nil { camera = .automatic }
        }
        .onChange(of: selection) { old, id in
            guard let selected = routes.first(where: { $0.id == id }) else {
                camera = overview
                return
            }
            if old == nil { overview = camera }
            let points = HikingCoordinates.project(selected.geometry?.lines ?? []).flatMap { $0 }
            guard !points.isEmpty else { return }
            let rect = points.reduce(MKMapRect.null) { bounds, coordinate in
                bounds.union(MKMapRect(origin: MKMapPoint(coordinate), size: MKMapSize(width: 1, height: 1)))
            }
            // Preserve nearby distance labels while keeping small tracks legible.
            let span = max(rect.width, rect.height)
            let padding = max(200, span * 0.25, min(span * 3, (visibleWidth - span) / 2))
            camera = .rect(rect.insetBy(dx: -padding, dy: -padding))
        }
        .buttonStyle(.plain)
        .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted))
        .mapControls { MapScaleView() }
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 80).allowsHitTesting(false) }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: overviewInset).allowsHitTesting(false) }
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .top) {
            HStack {
                Button("账户", systemImage: "person.crop.circle", action: account)
                    .accessibilityIdentifier("hiking.home.account")
                Spacer()
                Menu {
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

    private var markers: [HomeRouteMarker] {
        HomeRouteMarker.make(routes, unitsPerPoint: visibleWidth / max(1, mapWidth), selected: selection)
    }

    private func markerButton(_ marker: HomeRouteMarker) -> some View {
        let active = selection == marker.id
        let title = active ? marker.route.homeMapLabel : marker.label
        return Button { selection = marker.id } label: {
            Text(title)
                .font(.caption.bold()).fixedSize()
                .padding(.horizontal, 9).padding(.vertical, 6)
                .foregroundStyle(active ? Color.white : .black)
                .background(active ? Color(red: 0.04, green: 0.32, blue: 0.19) : .white, in: Capsule())
                .overlay { Capsule().stroke(.white, lineWidth: 1) }
                .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(marker.route.title + " " + title)
    }
}
