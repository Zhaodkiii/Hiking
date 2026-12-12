import MapKit
import SwiftUI

struct HikingRouteBrowseMap: View {
    let api: DestinationAPI
    let routes: [HikingPublishedRoute]
    let title: String
    var selectRoute: ((HikingPublishedRoute) -> Void)?

    @State private var camera: MapCameraPosition = .automatic
    @State private var selectedID: String?
    private var mappedRoutes: [HikingPublishedRoute] {
        routes.filter { route in route.geometry?.lines.contains { $0.count >= 2 } == true }
    }
    private var selectedRoute: HikingPublishedRoute? {
        mappedRoutes.first { $0.versionId == selectedID } ?? mappedRoutes.first
    }

    var body: some View {
        Group {
            if mappedRoutes.isEmpty {
                ContentUnavailableView("当前线路没有地图轨迹", systemImage: "map")
            } else {
                Map(position: $camera) {
                    ForEach(mappedRoutes, id: \.versionId) { route in
                        let selected = route.versionId == selectedRoute?.versionId
                        if let source = route.geometry?.lines {
                            let lines = HikingCoordinates.project(source)
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                if line.count >= 2 {
                                    MapPolyline(coordinates: line)
                                        .stroke(selected ? HikingDiscoveryStyle.action : Color.teal.opacity(0.66),
                                                style: StrokeStyle(lineWidth: selected ? 5 : 3, lineCap: .round, lineJoin: .round))
                                }
                            }
                            if let start = lines.first(where: { $0.count >= 2 })?.first {
                                Annotation(route.title, coordinate: start, anchor: .center) {
                                    Button { selectedID = route.versionId } label: {
                                        Image(systemName: "flag.fill").font(.subheadline.weight(.semibold))
                                            .foregroundStyle(selected ? Color.white : HikingDiscoveryStyle.forest)
                                            .frame(width: 44, height: 44)
                                            .background(selected ? HikingDiscoveryStyle.action : HikingDiscoveryStyle.card, in: .circle)
                                            .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(route.title + "起点")
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                                .annotationTitles(.hidden)
                            }
                        }
                    }
                }
                .mapControls { MapCompass(); MapScaleView() }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let selectedRoute {
                        NavigationLink {
                            HikingPublishedRouteView(api: api, initial: selectedRoute, selectRoute: selectRoute)
                        } label: {
                            HStack {
                                HikingPublicRouteRow(route: selectedRoute)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .frame(maxWidth: 520, alignment: .leading)
                            .background(HikingDiscoveryStyle.card, in: .rect(cornerRadius: 18))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16).padding(.bottom, 8)
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if mappedRoutes.count > 1 {
                    Menu("切换线路", systemImage: "list.bullet") {
                        ForEach(mappedRoutes, id: \.versionId) { route in
                            Button(route.title) { selectedID = route.versionId }
                        }
                    }
                }
            }
        }
    }
}
