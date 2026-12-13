import MapKit
import SwiftUI

private extension View {
    func guideSection() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }
}

struct HikingDestinationSights: View {
    let destination: HikingDestination
    let api: DestinationAPI
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    private var sights: [HikingDestinationPoint] { destination.guide?.sights ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("特色景观").font(.title2.bold())
                Spacer()
                NavigationLink {
                    List(sights) { point in
                        NavigationLink { detail(point) } label: {
                            Label(point.name, systemImage: "mountain.2")
                        }
                    }.navigationTitle("特色景观")
                } label: {
                    Text("全部 \(sights.count) 处 ›").font(.subheadline)
                }
            }.padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(sights) { point in
                        NavigationLink { detail(point) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                photo(point).aspectRatio(1.36, contentMode: .fit)
                                    .clipShape(.rect(cornerRadius: 12))
                                Text(point.name + "  ›").font(.headline)
                                if !point.routeIds.isEmpty {
                                    Text("\(point.routeIds.count) 条线路经过").font(.footnote).foregroundStyle(.secondary)
                                }
                            }.frame(width: 166)
                        }.buttonStyle(.plain)
                    }
                }.scrollTargetLayout()
            }.contentMargins(.horizontal, 20).scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
        }.padding(.vertical, 20)
    }

    private func photo(_ point: HikingDestinationPoint) -> some View {
        Color(uiColor: .secondarySystemBackground).overlay {
            AsyncImage(url: point.photoUrl.flatMap(URL.init(string:))) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { Image(systemName: "mountain.2").font(.largeTitle).foregroundStyle(.secondary) }
            }
        }.clipped().accessibilityHidden(true)
    }

    private func detail(_ point: HikingDestinationPoint) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if point.photoUrl != nil { photo(point).aspectRatio(1.5, contentMode: .fit) }
                if let description = point.description { Text(description) }
                HikingPointLocation(point: point)
                if !point.routeIds.isEmpty {
                    Text("经过这里的线路").font(.title2.bold())
                    ForEach(Array(point.routeIds.enumerated()), id: \.element) { index, id in
                        HikingSightRoute(api: api, destinationID: destination.id, routeID: id,
                                         index: index, selectRoute: selectRoute)
                        Divider()
                    }
                }
            }.guideSection()
        }.navigationTitle(point.name)
    }
}

private struct HikingSightRoute: View {
    let api: DestinationAPI
    let destinationID: String
    let routeID: String
    let index: Int
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var route: HikingPublishedRoute?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let route {
                NavigationLink {
                    HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                } label: {
                    HikingDestinationTrailRow(route: route, color: HikingTrailPalette.color(at: index))
                }.buttonStyle(.plain)
            } else if failed {
                Button("线路暂不可用，点击重试") { attempt += 1 }
            } else { ProgressView() }
        }.task(id: attempt) {
            guard route == nil else { return }
            failed = false
            let value = try? await api.currentRoute(routeID)
            guard !Task.isCancelled else { return }
            if let value, value.destinationId == destinationID { route = value }
            else { failed = true }
        }
    }
}

private struct HikingPointLocation: View {
    let point: HikingDestinationPoint
    var body: some View {
        if let coordinate = point.coordinate {
            Button {
                let item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
                                     address: nil)
                item.name = point.name
                item.openInMaps()
            } label: { Label("在地图中打开", systemImage: "map") }
        }
    }
}

struct HikingDestinationTransport: View {
    let destination: HikingDestination
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("交通与服务").font(.title2.bold()).padding(.bottom, 10)
            if let transport = destination.guide?.transport {
                DisclosureGroup {
                    Text(transport).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                } label: { Label("如何到达", systemImage: "bus").frame(minHeight: 48) }
            }
            ForEach(destination.guide?.services ?? []) { point in
                Divider()
                if point.description != nil || point.coordinate != nil {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 10) {
                            if let description = point.description { Text(description) }
                            HikingPointLocation(point: point)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                    } label: { Label(point.name, systemImage: "mappin.and.ellipse").frame(minHeight: 48) }
                } else { Label(point.name, systemImage: "mappin.and.ellipse").frame(minHeight: 48) }
            }
        }.guideSection()
    }
}

struct HikingDestinationPlans: View {
    let destination: HikingDestination
    @Environment(\.hikingPlanningActions) private var planning
    var body: some View {
        if let api = planning.api {
            OutingCalendar(api: api, place: .init(id: destination.id, name: destination.name))
                .id("\(destination.id)-\(api.accountID ?? 0)")
        }
    }
}

struct HikingDestinationUpdates: View {
    let destination: HikingDestination
    @State private var expanded = false
    var body: some View {
        let entries = destination.guide?.updates ?? []
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("地点动态").font(.title2.bold())
                Spacer()
                if entries.count > 2 { Button(expanded ? "收起" : "查看全部") { expanded.toggle() } }
            }
            ForEach(entries.indices.prefix(expanded ? entries.count : 2), id: \.self) { i in
                if i != 0 { Divider() }
                Text(entries[i].title).font(.headline)
                if let body = entries[i].body { Text(body) }
                Text(entries[i].date).font(.footnote).foregroundStyle(.secondary)
            }
        }.guideSection()
    }
}
