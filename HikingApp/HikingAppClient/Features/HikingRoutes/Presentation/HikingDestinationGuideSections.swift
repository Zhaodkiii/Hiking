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

    @State private var selectedPhoto = 0
    // The featured sight can also appear in the gallery. Match the tapped view independently of paging.
    private enum PhotoSource: Hashable { case featured, gallery(Int) }
    @Namespace private var photoTransition
    @State private var photoSource: PhotoSource = .featured
    @State private var showingPhotos = false

    var body: some View {
        let photos = destination.galleryPhotos
        VStack(alignment: .leading, spacing: 16) {
            if let first = sights.first {
                Text(L10n.ui("必看景观")).font(.title2.bold())
                if let url = first.photoUrl.flatMap(URL.init(string:)), let index = photos.firstIndex(of: url) {
                    Button { showPhoto(index, featured: true) } label: {
                        photo(first).aspectRatio(1.94, contentMode: .fit)
                    }.buttonStyle(.plain)
                    .matchedTransitionSource(id: PhotoSource.featured, in: photoTransition)
                    .accessibilityLabel(L10n.ui("查看{1}照片", "\(first.name)"))
                }
                NavigationLink { detail(first) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        sightTitle(first)
                        if let description = first.description {
                            Text(description).font(.subheadline).lineLimit(3).foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityIdentifier("destination.sight.\(first.name)")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 16) {
                    ForEach(sights.dropFirst()) { point in
                        NavigationLink { detail(point) } label: {
                            VStack(spacing: 8) {
                                photo(point).aspectRatio(1.45, contentMode: .fit)
                                sightTitle(point)
                            }
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("destination.sight.\(point.name)")
                    }
                }
            }
            if !photos.isEmpty {
                HStack {
                    Text(L10n.ui("地点相册")).font(.title2.bold())
                    Spacer()
                    Button(L10n.ui("查看全部")) { showPhoto(0) }.font(.subheadline.weight(.semibold))
                }
                HStack(spacing: 8) {
                    ForEach(Array(photos.prefix(3).enumerated()), id: \.offset) { index, url in
                        Button { showPhoto(index) } label: {
                            DestinationPhoto(url: url)
                                .aspectRatio(1.1, contentMode: .fit)
                                .clipShape(.rect(cornerRadius: 12))
                        }.buttonStyle(.plain)
                        .matchedTransitionSource(id: PhotoSource.gallery(index), in: photoTransition)
                        .accessibilityLabel(L10n.ui("查看第 {1} 张照片", "\(index + 1)"))
                    }
                }
            }
            if sights.isEmpty && photos.isEmpty {
                ContentUnavailableView(L10n.ui("暂无景观资料"), systemImage: "mountain.2",
                                       description: Text(L10n.ui("这个地点还没有公开的景点或照片。")))
            }
        }
        .guideSection()
        .imagePreviewPresentation(isPresented: $showingPhotos, sourceID: photoSource, in: photoTransition) {
            DestinationGallery(destination: destination, selection: $selectedPhoto)
        }
    }

    private func showPhoto(_ index: Int, featured: Bool = false) {
        photoSource = featured ? .featured : .gallery(index)
        selectedPhoto = index
        showingPhotos = true
    }

    private func sightTitle(_ point: HikingDestinationPoint) -> some View {
        HStack {
            Text(point.name).font(.headline)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
        }
    }

    private func photo(_ point: HikingDestinationPoint) -> some View {
        DestinationPhoto(url: point.photoUrl.flatMap(URL.init(string:)))
            .clipShape(.rect(cornerRadius: 13))
    }

    private func detail(_ point: HikingDestinationPoint) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if point.photoUrl != nil { photo(point).aspectRatio(1.5, contentMode: .fit) }
                if let description = point.description { Text(description) }
                if let coordinate = point.coordinate {
                    let center = HikingCoordinates.mapPoint(coordinate)
                    Map(initialPosition: .region(.init(center: center, latitudinalMeters: 1800, longitudinalMeters: 1800)),
                        interactionModes: []) {
                        Marker(point.name, systemImage: "mountain.2.fill", coordinate: center).tint(.orange)
                    }
                    .mapStyle(.standard(elevation: .realistic))
                    .frame(height: 168)
                    .clipShape(.rect(cornerRadius: 14))
                    .allowsHitTesting(false)
                    HikingPointLocation(point: point)
                }
                if !point.routeIds.isEmpty {
                    Text(L10n.ui("经过这里的线路")).font(.title2.bold())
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
                Button(L10n.ui("线路暂不可用，点击重试")) { attempt += 1 }
            } else { ProgressView() }
        }.task(id: attempt) {
            guard route == nil else { return }
            failed = false
            let value = await api.routePreview(routeID: routeID)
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
            } label: { Label(L10n.ui("在地图中打开"), systemImage: "map") }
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
                Text(L10n.ui("地点动态")).font(.title2.bold())
                Spacer()
                if entries.count > 2 { Button(expanded ? L10n.ui("收起") : L10n.ui("查看全部")) { expanded.toggle() } }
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
