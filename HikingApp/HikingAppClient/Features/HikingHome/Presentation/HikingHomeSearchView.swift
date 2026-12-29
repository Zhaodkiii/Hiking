import CoreLocation
import SwiftUI
import UIKit

struct HomeSearchDrawer {
    let session: HomeSearchSession
    let api: DestinationAPI
    let region: String
    let close: () -> Void
    let showPlace: (HomeExploreGroup) -> Void
    let openDetail: (HikingHomeDestination) -> Void
    let showLocation: (CLLocationCoordinate2D) -> Void
}

struct HikingHomeSearchView: View {
    let drawer: HomeSearchDrawer
    let headerPan: HomePanelPan
    let contentPan: HomePanelPan
    let travel: CGFloat
    @Bindable private var session: HomeSearchSession
    @AppStorage private var historyData: Data
    @State private var confirmClear = false
    @State private var pendingRecent: RecentSearch?
    @State private var message: String?
    @State private var location = SearchLocation()
    @State private var closingAfterKeyboard = false

    init(drawer: HomeSearchDrawer, headerPan: HomePanelPan, contentPan: HomePanelPan, travel: CGFloat) {
        self.drawer = drawer
        self.headerPan = headerPan
        self.contentPan = contentPan
        self.travel = travel
        self.session = drawer.session
        let api = drawer.api
        let owner = api.accountID.map(String.init) ?? "guest"
        _historyData = AppStorage(wrappedValue: Data(), "HikingHome.searchHistory.\(api.baseURL.absoluteString).\(owner)")
    }

    private var term: String { session.term }

    private var history: [RecentSearch] {
        get { (try? JSONDecoder().decode([RecentSearch].self, from: historyData)) ?? [] }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue) { historyData = data }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(.rect)
                .gesture(headerPan)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { session.headerHeight = $0 }
            Group {
                if term.isEmpty {
                    List { startContent }
                } else {
                    HikingHomeSearchResults(api: drawer.api, region: drawer.region, term: term,
                                            session: session, places: session.places, routes: session.routes, showPlace: drawer.showPlace, open: select)
                        .id(term)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: {
                session.motion.offset = $1
            }
            .onScrollPhaseChange { _, phase, context in
                let geometry = context.geometry
                session.motion.update(phase, offset: geometry.contentOffset.y + geometry.contentInsets.top)
            }
            .gesture(contentPan)
            .opacity(session.selected == nil ? (travel > 0 ? 1 : 0) : min(1, max(0, travel / 24 - 1)))
            .allowsHitTesting(session.stop != .map)
            .accessibilityHidden(session.stop == .map)
            .overlay(alignment: .top) {
                if let group = session.selected {
                    previewCard(group)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(.rect)
                        .gesture(headerPan)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { session.previewHeight = $0 }
                        .opacity(max(0, 1 - travel / 24))
                        .allowsHitTesting(session.stop == .map)
                        .accessibilityHidden(session.stop != .map)
                }
            }
        }
        .onChange(of: session.focused) {
            if session.focused { session.stop = .list }
        }
        .listStyle(.plain)
        .buttonStyle(.plain)
        .tint(HikingHomeColor.ink)
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollDismissesKeyboard(.interactively)
        .allowsHitTesting(!closingAfterKeyboard)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            session.keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            session.keyboardVisible = false
            if closingAfterKeyboard { drawer.close() }
        }
        .task(id: closingAfterKeyboard) {
            // A keyboard switch can interrupt dismissal without a didHide notification.
            guard closingAfterKeyboard else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if closingAfterKeyboard { drawer.close() }
        }
        .accessibilityAction(.escape, cancelSearch)
        .task(id: pendingRecent) {
            if let pendingRecent { await openRecent(pendingRecent) }
        }
        .onChange(of: term) {
            if term.isEmpty { session.scope = .all }
            pendingRecent = nil
            location.cancel()
        }
        .onDisappear {
            session.keyboardVisible = false
            closingAfterKeyboard = false
            location.cancel()
        }
        .alert(L10n.ui("暂时无法打开"), isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button(L10n.ui("好"), role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private var searchHeader: some View {
        VStack(spacing: 0) {
            Capsule().fill(.tertiary).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity, minHeight: 26)
                .accessibilityLabel(L10n.ui("搜索面板"))
                .accessibilityAdjustableAction { direction in
                    session.focused = false
                    if direction == .increment { session.stop = session.stop == .map ? .preview : .list }
                    if direction == .decrement { session.stop = session.stop == .list ? .preview : .map }
                }
            HStack(spacing: 4) {
                DrawerSearchBar(query: $session.query, focused: $session.focused, submit: session.submit)
                    .frame(height: 48)
                Button(L10n.ui("取消"), action: cancelSearch).frame(minHeight: 44).fixedSize()
            }
            .padding(.leading, 8)
            .padding(.trailing, 16)
            if !term.isEmpty {
                Picker(L10n.ui("搜索范围"), selection: $session.scope) {
                    ForEach(SearchScope.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
    }

    private func previewCard(_ group: HomeExploreGroup) -> some View {
        HStack {
            Button {
                if let place = group.place { select(.place(place)) }
                else if let route = group.routes.first { select(.route(route)) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.place?.name ?? group.routes.first?.title ?? "").font(.headline).lineLimit(1)
                    Text(group.routes.first?.homeMetrics ?? L10n.ui("{1} 条线路", "\(group.place?.publishedRouteCount ?? 0)"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Text(L10n.ui("查看详情")).font(.subheadline).foregroundStyle(.tint)
            }
            Button(L10n.ui("返回结果"), systemImage: "xmark.circle.fill") {
                session.dismissPreview()
            }.labelStyle(.iconOnly).frame(width: 44, height: 44)
        }.padding(.horizontal).padding(.vertical, 10)
    }

    private func cancelSearch() {
        pendingRecent = nil
        location.cancel()
        closingAfterKeyboard = session.keyboardVisible
        session.focused = false
        if !session.keyboardVisible { drawer.close() }
    }

    @ViewBuilder private var startContent: some View {
        Section {
            Button {
                location.request { result in
                    switch result {
                    case .success(let coordinate):
                        session.focused = false
                        drawer.showLocation(coordinate)
                    case .failure(let error):
                        message = error.localizedDescription
                    }
                }
            } label: {
                SearchRow(title: L10n.ui("当前位置"), subtitle: L10n.ui("在地图上查看"), symbol: "location",
                          loading: location.isLoading)
            }
            .disabled(location.isLoading || pendingRecent != nil)
        }
        Section {
            if history.isEmpty {
                Text(L10n.ui("暂无最近搜索")).foregroundStyle(.secondary)
            } else {
                ForEach(history) { entry in
                    Button { pendingRecent = entry } label: {
                        SearchRow(title: entry.title, subtitle: entry.summary ?? entry.kind.title, symbol: entry.kind.symbol,
                                  loading: pendingRecent == entry)
                    }
                    .disabled(pendingRecent != nil || location.isLoading)
                    .swipeActions {
                        Button(L10n.ui("删除"), role: .destructive) { history.removeAll { $0.id == entry.id } }
                    }
                }
            }
        } header: {
            HStack {
                Text(L10n.ui("最近搜索"))
                Spacer()
                if !history.isEmpty {
                    Button(L10n.ui("清空")) { confirmClear = true }
                        .disabled(pendingRecent != nil)
                        .confirmationDialog(L10n.ui("清空最近搜索？"), isPresented: $confirmClear, titleVisibility: .visible) {
                            Button(L10n.ui("清空最近搜索"), role: .destructive) { history = [] }
                        }
                }
            }
        }
    }

    private func select(_ item: HikingHomeDestination) {
        guard let entry = RecentSearch(item) else { return }
        history = [entry] + Array(history.filter { $0.id != entry.id }.prefix(9))
        session.focused = false
        drawer.openDetail(item)
    }

    private func openRecent(_ entry: RecentSearch) async {
        defer { if pendingRecent == entry { pendingRecent = nil } }
        do {
            let item: HikingHomeDestination
            switch entry.kind {
            case .place: item = .place(try await drawer.api.destination(entry.targetID))
            case .route: item = .route(try await drawer.api.routeMetadata(routeID: entry.targetID))
            }
            try Task.checkCancellation()
            guard pendingRecent == entry else { return }
            select(item)
        } catch {
            guard !Task.isCancelled, pendingRecent == entry else { return }
            message = error.localizedDescription
        }
    }
}

// A system search bar that stays inside the moving drawer, independent of the navigation bar.
private struct DrawerSearchBar: UIViewRepresentable {
    @Binding var query: String
    @Binding var focused: Bool
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.placeholder = L10n.ui("搜索地点或线路")
        bar.autocorrectionType = .no
        bar.autocapitalizationType = .none
        bar.searchTextField.accessibilityIdentifier = "hiking.home.search.field"
        bar.delegate = context.coordinator
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        context.coordinator.parent = self
        if bar.text != query && bar.searchTextField.markedTextRange == nil { bar.text = query }
        if focused && !bar.searchTextField.isFirstResponder {
            DispatchQueue.main.async { [weak bar] in
                guard let bar, bar.window != nil, focused else { return }
                bar.searchTextField.becomeFirstResponder()
            }
        } else if !focused && bar.searchTextField.isFirstResponder {
            bar.searchTextField.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: DrawerSearchBar
        init(_ parent: DrawerSearchBar) { self.parent = parent }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) { parent.focused = true }
        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) { parent.focused = false }
        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { parent.submit(); searchBar.resignFirstResponder() }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            parent.query = searchText
        }
    }
}

private struct HikingHomeSearchResults: View {
    let api: DestinationAPI
    let region: String
    let term: String
    let session: HomeSearchSession
    let places: DiscoveryResults<HikingDestination>
    let routes: DiscoveryResults<HikingPublishedRoute>
    private var scope: SearchScope { session.scope }
    let showPlace: (HomeExploreGroup) -> Void
    let open: (HikingHomeDestination) -> Void

    @State private var initialLoadFinished = false

    private var showPlaces: Bool {
        scope != .routes && (!session.visiblePlaces.isEmpty || places.error != nil || places.cursor != nil)
    }

    private var showRoutes: Bool {
        scope != .places && (!session.visibleRoutes.isEmpty || routes.error != nil || routes.cursor != nil)
    }

    var body: some View {
        List {
            if !showPlaces && !showRoutes {
                if (scope != .routes && places.loading) || (scope != .places && routes.loading) {
                    ProgressView(L10n.ui("正在搜索…"))
                } else {
                    ContentUnavailableView.search(text: term)
                }
            }
            if showPlaces {
                Section(L10n.ui("地点")) {
                    ForEach(session.visiblePlaces) { place in
                        HStack(spacing: 4) {
                            Button { open(.place(place)) } label: {
                                SearchResultCard(title: place.name, term: term) {
                                    DestinationPhotoImage(url: place.galleryPhotos.first) { phase in
                                        if let image = phase.image {
                                            image.resizable().scaledToFill()
                                        } else {
                                            HikingHomeGeometrySample(geometry: place.geometry, fallback: "mountain.2.fill",
                                                                     tint: HikingHomeColor.ink)
                                        }
                                    }
                                } details: {
                                    Text(L10n.ui("{1} 条线路", "\(place.publishedRouteCount)"))
                                    if let summary = place.summary, !summary.isEmpty {
                                        Text(summary).lineLimit(1)
                                    }
                                }
                            }
                            mapButton(HomeExploreGroup(place: place, routes: []))
                        }
                    }
                    footer(places) { await loadPlaces(more: $0) }
                }
            }
            if showRoutes {
                Section(L10n.ui("线路")) {
                    ForEach(session.visibleRoutes) { route in
                        HStack(spacing: 4) {
                            Button { open(.route(route)) } label: {
                                SearchRouteCard(route: route, term: term)
                            }
                            mapButton(HomeExploreGroup(place: nil, routes: [route]))
                        }
                    }
                    footer(routes) { await loadRoutes(more: $0) }
                }
            }
        }
        .id(session.scope.rawValue + (session.area == nil ? "" : "-area"))
        .listSectionSpacing(.compact)
        .task(id: session.area == nil || places.error != nil ? nil : places.cursor) {
            if session.area != nil, places.cursor != nil, places.error == nil { await loadPlaces(more: true) }
        }
        .task(id: session.area == nil || routes.error != nil ? nil : routes.cursor) {
            if session.area != nil, routes.cursor != nil, routes.error == nil { await loadRoutes(more: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingDiscoveryChanged)) { notice in
            if notice.object as? Bool == true { places.reset(); routes.reset() }
            Task {
                async let placeResults: Void = loadPlaces(more: false)
                async let routeResults: Void = loadRoutes(more: false)
                _ = await (placeResults, routeResults)
            }
        }
        .task {
            guard !initialLoadFinished else { return }
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            async let placeResults: Void = loadPlaces(more: false)
            async let routeResults: Void = loadRoutes(more: false)
            _ = await (placeResults, routeResults)
            if !Task.isCancelled { initialLoadFinished = true }
        }
    }

    @ViewBuilder private func mapButton(_ group: HomeExploreGroup) -> some View {
        if group.coordinate != nil {
            Button(L10n.ui("在地图上查看"), systemImage: "map") {
                if group.place != nil { showPlace(group) } else { session.select(group) }
            }
                .labelStyle(.iconOnly)
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .accessibilityHint(group.place?.name ?? group.routes.first?.title ?? "")
        }
    }

    @ViewBuilder private func footer<Item>(_ page: DiscoveryResults<Item>,
                                          load: @escaping (Bool) async -> Void) -> some View {
        if let date = page.cachedAt { HikingBrowseCacheNotice(date: date) }
        if let error = page.error {
            Text(error).font(.footnote).foregroundStyle(.secondary)
            Button(L10n.ui("重试")) { Task { await load(page.cursor != nil) } }
        } else if page.loading {
            ProgressView()
        } else if page.cursor != nil {
            Button(L10n.ui("加载更多")) { Task { await load(true) } }.disabled(page.loading)
        }
    }

    private func loadPlaces(more: Bool) async {
        await places.load(more: more) { cursor, cache in
            try await api.destinations(query: term, region: region, cursor: cursor, onCache: cache)
        }
    }

    private func loadRoutes(more: Bool) async {
        await routes.load(more: more) { cursor, cache in
            try await api.homeRoutes(query: term, region: region, limit: 20, cursor: cursor, onCache: cache)
        }
    }
}

private struct SearchResultCard<Preview: View, Details: View>: View {
    let title: String
    let term: String
    @ViewBuilder let preview: () -> Preview
    @ViewBuilder let details: () -> Details

    private var highlightedTitle: AttributedString {
        var result = AttributedString(title)
        guard !term.isEmpty else { return result }
        var remaining = result.startIndex..<result.endIndex
        while let match = result[remaining].range(of: term, options: .caseInsensitive) {
            result[match].foregroundColor = HikingHomeColor.ochre
            result[match].font = .body.bold()
            remaining = match.upperBound..<result.endIndex
        }
        return result
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HikingHomeColor.moss
                .frame(width: 76, height: 76)
                .overlay { preview() }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(highlightedTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                details()
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct SearchRouteCard: View {
    let route: HikingPublishedRoute
    let term: String

    var body: some View {
        SearchResultCard(title: route.title, term: term) {
            HikingTrailThumbnail(geometry: route.geometry, color: HikingHomeColor.ink,
                                 size: CGSize(width: 76, height: 76), background: .clear)
        } details: {
            Text(route.searchMetrics)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            difficulty
        }
    }

    private var difficultyColor: Color {
        switch HikingRouteDifficulty(rawValue: route.difficulty) {
        case .easy: HikingHomeColor.ink
        case .moderate: HikingHomeColor.ochre
        case .hard, .expert: .red
        case nil: .secondary
        }
    }

    private var difficulty: some View {
        HStack(spacing: 8) {
            Text(route.difficultyTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(difficultyColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(difficultyColor.opacity(0.1), in: Capsule())
            if let place = route.destinationName, !place.isEmpty, !route.title.contains(place) {
                Text(place).font(.caption).lineLimit(1)
            }
        }
    }
}

private struct SearchRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    var loading = false
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(HikingHomeColor.ink)
                .frame(width: 36, height: 36)
                .background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

private struct RecentSearch: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case place, route
        var title: String { self == .place ? L10n.ui("地点") : L10n.ui("线路") }
        var symbol: String { self == .place ? "mappin" : "figure.hiking" }
    }

    let kind: Kind
    let targetID: String
    let title: String
    let summary: String?
    var id: String { kind.rawValue + ":" + targetID }

    init?(_ item: HikingHomeDestination) {
        switch item {
        case .place(let place):
            kind = .place
            targetID = place.id
            title = place.name
            summary = L10n.ui("地点 · {1} 条线路", "\(place.publishedRouteCount)")
        case .route(let route):
            kind = .route
            targetID = route.id
            title = route.title
            summary = route.homeSummary
        default: return nil
        }
    }
}

@MainActor @Observable
private final class SearchLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
    enum Failure: LocalizedError {
        case permission, unavailable

        var errorDescription: String? {
            switch self {
            case .permission: L10n.ui("请在系统设置中允许 Hiking 使用定位。")
            case .unavailable: L10n.ui("暂时无法获取当前位置，请稍后重试。")
            }
        }
    }

    private let manager = CLLocationManager()
    private var completion: ((Result<CLLocationCoordinate2D, Failure>) -> Void)?
    var isLoading: Bool { completion != nil }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func request(_ completion: @escaping (Result<CLLocationCoordinate2D, Failure>) -> Void) {
        guard !isLoading else { return }
        self.completion = completion
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            locationManagerDidChangeAuthorization(manager)
        }
    }

    func cancel() {
        completion = nil
        manager.stopUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard isLoading else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .notDetermined: break
        default: finish(.failure(.permission))
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last, fix.horizontalAccuracy >= 0,
              abs(fix.timestamp.timeIntervalSinceNow) < 60,
              CLLocationCoordinate2DIsValid(fix.coordinate) else {
            finish(.failure(.unavailable))
            return
        }
        finish(.success(fix.coordinate))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(.failure((error as? CLError)?.code == .denied ? .permission : .unavailable))
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Failure>) {
        let handler = completion
        completion = nil
        handler?(result)
    }
}
