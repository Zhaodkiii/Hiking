import SwiftUI
import MapKit

struct HikingMapSearchTarget {
    let id = UUID()
    let name: String
    let coordinate: CLLocationCoordinate2D
}

struct HikingMapPlaceSearch: View {
    let center: CLLocationCoordinate2D?
    let onSelect: (HikingMapSearchTarget) -> Void
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var message: String?
    @State private var search: MKLocalSearch?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.ui("搜索地点")).font(.headline)
            HStack {
                TextField(L10n.ui("山峰、步道口或地名"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .onSubmit(submit)
                Button(L10n.ui("搜索"), action: submit)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if search != nil { ProgressView(L10n.ui("正在搜索")) }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            ForEach(results, id: \.self) { item in
                Button {
                    onSelect(.init(name: item.name ?? L10n.ui("搜索地点"), coordinate: item.location.coordinate))
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.name ?? L10n.ui("地点"))
                        if let address = item.address?.shortAddress {
                            Text(address).font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        }
        .onChange(of: query) { reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        search?.cancel()
        search = nil
        results = []
        message = nil
    }

    private func submit() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        reset()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = term
        if let center {
            request.region = MKCoordinateRegion(center: HikingCoordinates.mapPoint(center), latitudinalMeters: 30_000, longitudinalMeters: 30_000)
        }
        let lookup = MKLocalSearch(request: request)
        search = lookup
        Task { @MainActor in
            do {
                let response = try await lookup.start()
                guard search === lookup else { return }
                results = response.mapItems
                if results.isEmpty { message = L10n.ui("没有找到地点，可换个名称再试。") }
            } catch {
                guard search === lookup else { return }
                message = (error as NSError).code == MKError.placemarkNotFound.rawValue
                    ? L10n.ui("没有找到地点，可换个名称再试。") : L10n.ui("地点搜索暂不可用，请检查网络后重试。")
            }
            search = nil
        }
    }
}

struct HikingMapLayerTile: View {
    let center: CLLocationCoordinate2D?
    let mapType: MKMapType
    let label: String
    let symbol: String
    @State private var thumbnail: UIImage?

    // Refresh when the user changes area or map style, rather than for every GPS fix.
    private var areaKey: String {
        guard let center else { return "unknown" }
        return "\(Int(center.latitude * 100))-\(Int(center.longitude * 100))-\(mapType.rawValue)"
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
            } else {
                Color(.secondarySystemBackground).overlay(Image(systemName: symbol))
            }
            Text(label).font(.caption2.bold()).padding(.horizontal, 4)
                .background(.regularMaterial, in: Capsule()).padding(3)
        }
        .frame(width: 78, height: 56).clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white, lineWidth: 2))
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
        .task(id: areaKey) {
            thumbnail = nil
            guard let center else { return }
            let options = MKMapSnapshotter.Options()
            options.region = MKCoordinateRegion(center: HikingCoordinates.mapPoint(center), latitudinalMeters: 1800, longitudinalMeters: 1800)
            switch mapType {
            case .hybrid: options.preferredConfiguration = MKHybridMapConfiguration()
            case .satellite: options.preferredConfiguration = MKImageryMapConfiguration()
            default: options.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic)
            }
            options.size = CGSize(width: 100, height: 72)
            let snapshotter = MKMapSnapshotter(options: options)
            let result = try? await snapshotter.start()
            if !Task.isCancelled { thumbnail = result?.image }
        }
    }
}
