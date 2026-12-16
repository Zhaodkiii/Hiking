import MapKit
import SwiftUI

struct HikingHomeMap: View {
    let groups: [HikingHomeGroup]
    @Binding var selection: String?
    let preview: () -> Void
    let account: () -> Void
    let panelHeight: CGFloat
    @State private var camera = MapCameraPosition.automatic
    @State private var marker: String?
    @State private var overview: MapCameraPosition = .automatic
    @State private var satellite = false
    @Namespace private var scope

    var body: some View {
        Map(position: $camera, selection: $marker, scope: scope) {
            UserAnnotation()
            if let group = groups.first(where: { $0.id == selection }) {
                ForEach(Array(group.routes.enumerated()), id: \.element.id) { index, route in
                    ForEach(Array(HikingCoordinates.project(route.geometry?.lines ?? []).enumerated()), id: \.offset) { _, line in
                        MapPolyline(coordinates: line).stroke(.white, lineWidth: 6)
                        MapPolyline(coordinates: line).stroke(HikingTrailPalette.color(at: index), lineWidth: 4)
                    }
                }
            }
            if selection == nil {
                ForEach(groups) { group in
                    if let point = group.coordinate {
                        Marker(group.markerTitle, systemImage: group.routes.first?.destinationId == nil ? "figure.hiking" : "mountain.2.fill",
                               coordinate: HikingCoordinates.display(point))
                            .tint(Color(uiColor: .systemGreen))
                            .tag(group.id)
                    }
                }
            }
        }
        .onChange(of: marker) { _, id in
            guard let id else { return }
            marker = nil
            selection = id
            preview()
        }
        .onChange(of: selection) { old, id in
            guard let selected = groups.first(where: { $0.id == id }) else {
                camera = overview
                return
            }
            if old == nil { overview = camera }
            let points = selected.routes.flatMap { HikingCoordinates.project($0.geometry?.lines ?? []).flatMap { $0 } }
            guard !points.isEmpty else { return }
            let rect = points.reduce(MKMapRect.null) { bounds, coordinate in
                bounds.union(MKMapRect(origin: MKMapPoint(coordinate), size: MKMapSize(width: 1, height: 1)))
            }
            let padding = max(200, max(rect.width, rect.height) * 0.18)
            camera = .rect(rect.insetBy(dx: -padding, dy: -padding))
        }
        .buttonStyle(.plain)
        .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted))
        .mapControls { MapScaleView() }
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 80).allowsHitTesting(false) }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: panelHeight).allowsHitTesting(false) }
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
                    Button("显示全部标记", systemImage: "viewfinder") { overview = .automatic; selection = nil; camera = .automatic }
                } label: { Label("图层", systemImage: "square.2.layers.3d") }
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.glass).controlSize(.large)
            .buttonBorderShape(.circle).padding(.horizontal, 16).padding(.top, 8)
        }
        .overlay(alignment: .bottomTrailing) {
            MapUserLocationButton(scope: scope)
                .padding(.trailing, 16).padding(.bottom, panelHeight + 16)
        }
        .mapScope(scope)
    }
}
