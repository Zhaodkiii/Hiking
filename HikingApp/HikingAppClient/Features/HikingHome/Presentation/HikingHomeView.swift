import SwiftUI

struct HikingHomeView: View {
    @ObservedObject var recording: HikingRecordingSession
    let destinationAPI: DestinationAPI
    let selectPublishedRoute: (HikingPublishedRoute) -> Void
    let adminCapabilities: [String]
    let openRecording: () -> Void
    let session: UserSession?
    let onAccountEntryTap: () -> Void

    @AppStorage("HikingHome.region") private var region = ""
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var regions: [HikingRegion] = []
    @State private var regionsError = false
    @State private var destinations = HikingHomeFeed<HikingDestination>()
    @State private var routes = HikingHomeFeed<HikingPublishedRoute>()
    @State private var showsRegions = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                VStack(spacing: 16) {
                    header
                    search
                }
                if recording.canResume { currentActivity } else { discoveryHero }
                shortcuts
                destinationSection
                routeSection
                if let record = recording.records.first { recentActivity(record) }
                if adminCapabilities.contains("view") {
                    NavigationLink {
                        HikingDestinationManagementView(api: destinationAPI, capabilities: adminCapabilities)
                            .toolbarVisibility(.visible, for: .navigationBar)
                    } label: {
                        actionRow("目的地管理", symbol: "mappin.and.ellipse")
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 22)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
        }
        .background(HikingHomeColor.paper.ignoresSafeArea())
        .toolbarVisibility(.hidden, for: .navigationBar)
        .refreshable { await refresh() }
        .task(id: region) { await refresh() }
        .task { await loadRegions() }
        .sheet(isPresented: $showsRegions) { regionPicker }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Hiking")
                .font(.system(.largeTitle, design: .serif, weight: .bold))
                .foregroundStyle(HikingHomeColor.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            Button { showsRegions = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "location")
                    Text(region.isEmpty ? "全部地区" : regionName(region))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(.rect)
                .foregroundStyle(HikingHomeColor.ink)
                .background(HikingHomeColor.surface, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择地区")
            .accessibilityValue(region.isEmpty ? "全部地区" : regionName(region))
            .accessibilityIdentifier("hiking.home.region")
            Button(action: onAccountEntryTap) {
                Image(systemName: session?.isDeviceAccount == false ? "person.crop.circle.fill" : "person.crop.circle")
                    .font(.system(size: 24))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(HikingHomeColor.ink)
                    .background(HikingHomeColor.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("账户")
            .accessibilityIdentifier("hiking.home.account")
        }
    }

    private var search: some View {
        NavigationLink {
            discover(startSearching: true)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").fontWeight(.semibold)
                Text("搜索目的地或线路")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
            }
            .font(.subheadline)
            .foregroundStyle(HikingHomeColor.muted)
            .padding(.horizontal, 15)
            .frame(minHeight: 51)
            .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .strokeBorder(HikingHomeColor.border)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hiking.home.search")
    }

    private var discoveryHero: some View {
        NavigationLink {
            discover()
        } label: {
            HikingHomeHero()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("探索徒步线路")
        .accessibilityIdentifier("hiking.home.explore")
    }

    private var currentActivity: some View {
        Button(action: openRecording) {
            VStack(alignment: .leading, spacing: 12) {
                Label(recording.phase == .paused ? "徒步已暂停" : "正在记录徒步",
                      systemImage: recording.phase == .paused ? "pause.circle.fill" : "record.circle")
                    .font(.title2.bold())
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text("\(recording.distanceMeters / 1_000, format: .number.precision(.fractionLength(2))) km · \(duration(recording.seconds))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(HikingHomeColor.cream)
                }
                Label("继续记录", systemImage: "arrow.right")
                    .font(.subheadline.weight(.bold))
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
            .padding(20)
            .foregroundStyle(.white)
            .background(HikingHomeColor.pine, in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hiking.home.continue")
    }

    private var shortcuts: some View {
        let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if recording.canResume {
                NavigationLink {
                    discover()
                } label: {
                    actionRow("找徒步线路", symbol: "map")
                }
                .buttonStyle(.plain)
            } else {
                Button(action: openRecording) {
                    actionRow("记录徒步", symbol: "figure.hiking")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.record")
            }
            NavigationLink {
                history
            } label: {
                actionRow("活动历史", symbol: "clock.arrow.circlepath")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.history")
        }
    }

    private func actionRow(_ title: String, symbol: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.headline)
                .frame(width: 35, height: 35)
                .background(HikingHomeColor.moss, in: Circle())
            Text(title)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(HikingHomeColor.ink)
        .padding(10)
        .frame(minHeight: 59)
        .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(HikingHomeColor.border) }
        .contentShape(.rect)
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("目的地") {
                NavigationLink("全部地点") { discover() }
            }
            switch destinations.content(for: region) {
            case .loading:
                loadingRow("正在加载目的地")
            case .failed:
                statusRow("暂时无法加载目的地", symbol: "wifi.exclamationmark") {
                    Button("重试") { Task { await loadDestinations(region) } }
                }
            case .ready(let items, let cacheDate):
                if let cacheDate { cacheLabel(cacheDate) }
                if items.isEmpty {
                    statusRow("这个地区暂无公开目的地", symbol: "mappin.slash") { EmptyView() }
                } else {
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: dynamicType.isAccessibilitySize ? 1 : 2)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(items) { place in
                            NavigationLink {
                                HikingDestinationDetailView(api: destinationAPI, initial: place, selectRoute: selectPublishedRoute)
                                    .toolbarVisibility(.visible, for: .navigationBar)
                            } label: {
                                HikingHomeDestinationCard(place: place, regionName: regionName(place.regionCode))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("hiking.home.destination.\(place.id)")
                        }
                    }
                }
            }
        }
    }

    private var routeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("可探索的线路") {
                EmptyView()
            }
            switch routes.content(for: region) {
            case .loading:
                loadingRow("正在加载线路")
            case .failed:
                statusRow("暂时无法加载线路", symbol: "wifi.exclamationmark") {
                    Button("重试") { Task { await loadRoutes(region) } }
                }
            case .ready(let items, let cacheDate):
                if let cacheDate { cacheLabel(cacheDate) }
                if items.isEmpty {
                    statusRow("这个地区暂无公开线路", symbol: "map") { EmptyView() }
                } else {
                    VStack(spacing: 0) {
                        ForEach(items) { route in
                            if route.id != items.first?.id {
                                Divider().padding(.horizontal, 14)
                            }
                            NavigationLink {
                                HikingPublishedRouteView(api: destinationAPI, initial: route, selectRoute: selectPublishedRoute)
                                    .toolbarVisibility(.visible, for: .navigationBar)
                            } label: {
                                HikingHomeRouteRow(route: route)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("hiking.home.route.\(route.id)")
                        }
                    }
                    .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(HikingHomeColor.border) }
                }
            }
        }
    }

    private func recentActivity(_ record: HikingSavedRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("最近活动") {
                NavigationLink("查看历史") { history }
            }
            NavigationLink {
                HikingSavedActivityView(session: recording, record: record, onOpenRecording: openRecording)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "figure.hiking")
                        .font(.title3)
                        .frame(width: 47, height: 47)
                        .background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.activity).font(.headline)
                        Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(HikingHomeColor.muted)
                        Text("\(record.distanceMeters / 1_000, format: .number.precision(.fractionLength(2))) km · \(duration(record.seconds))")
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote)
                }
                .foregroundStyle(HikingHomeColor.ink)
                .padding(14)
                .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(HikingHomeColor.border) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.recentActivity")
        }
    }

    private func sectionHeading<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(HikingHomeColor.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
                .font(.footnote.weight(.semibold))
                .foregroundStyle(HikingHomeColor.ink)
        }
    }

    private func loadingRow(_ title: String) -> some View {
        ProgressView(title)
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .foregroundStyle(HikingHomeColor.muted)
            .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func statusRow<Action: View>(_ title: String, symbol: String, @ViewBuilder action: () -> Action) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .foregroundStyle(HikingHomeColor.muted)
            Spacer(minLength: 8)
            action().font(.footnote.weight(.semibold)).tint(HikingHomeColor.ink)
        }
        .padding(14)
        .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func cacheLabel(_ date: Date) -> some View {
        Label("上次更新 \(date.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock.arrow.circlepath")
            .font(.footnote)
            .foregroundStyle(HikingHomeColor.muted)
    }

    private var regionPicker: some View {
        NavigationStack {
            List {
                regionOption(code: "", name: "全部地区")
                ForEach(regions) { item in
                    regionOption(code: item.regionCode, name: item.name)
                }
                if regionsError {
                    Button("重新加载地区") { Task { await loadRegions() } }
                }
            }
            .navigationTitle("选择地区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showsRegions = false }
                }
            }
        }
        .tint(HikingHomeColor.ink)
        .presentationDetents([.medium, .large])
    }

    private func regionOption(code: String, name: String) -> some View {
        Button {
            region = code
            showsRegions = false
        } label: {
            HStack {
                Text(name)
                Spacer()
                if code == region { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(code == region ? .isSelected : [])
    }

    private func regionName(_ code: String) -> String {
        regions.first { $0.regionCode == code }?.name ?? code
    }

    private func discover(startSearching: Bool = false) -> some View {
        HikingDestinationDiscoveryView(api: destinationAPI, selectRoute: selectPublishedRoute, initialRegion: region,
                                       startSearching: startSearching)
            .toolbarVisibility(.visible, for: .navigationBar)
    }

    private var history: some View {
        HikingHistoryView(session: recording, onOpenRecording: openRecording)
            .toolbarVisibility(.visible, for: .navigationBar)
    }

    private func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(max(0, seconds)) 秒" }
        let minutes = seconds / 60
        return minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    private func refresh() async {
        let current = region
        async let places: Void = loadDestinations(current)
        async let listedRoutes: Void = loadRoutes(current)
        _ = await (places, listedRoutes)
    }

    private func loadDestinations(_ current: String) async {
        let request = destinations.start(region: current)
        var cacheDate: Date?
        do {
            let page = try await destinationAPI.destinations(region: current) { cacheDate = $0 }
            guard !Task.isCancelled, region == current else { return }
            destinations.complete(request, items: Array(page.items.filter { $0.publishedRouteCount > 0 }.prefix(4)), cacheDate: cacheDate)
        } catch {
            guard !Task.isCancelled, region == current else { return }
            destinations.fail(request)
        }
    }

    private func loadRoutes(_ current: String) async {
        let request = routes.start(region: current)
        var cacheDate: Date?
        do {
            let page = try await destinationAPI.homeRoutes(region: current, limit: 4) { cacheDate = $0 }
            guard !Task.isCancelled, region == current else { return }
            routes.complete(request, items: page.items, cacheDate: cacheDate)
        } catch {
            guard !Task.isCancelled, region == current else { return }
            routes.fail(request)
        }
    }

    private func loadRegions() async {
        regionsError = false
        let previous = regions
        var choices: [HikingRegion] = []
        var cursor: String?
        do {
            repeat {
                let page = try await destinationAPI.regions(cursor: cursor)
                try Task.checkCancellation()
                choices += page.items
                cursor = page.nextCursor
            } while cursor != nil && choices.count < 500
            regions = choices
        } catch {
            guard !Task.isCancelled else { return }
            regions = previous
            regionsError = true
        }
    }
}

private struct HikingHomeFeed<Item> {
    enum Content {
        case loading
        case failed
        case ready([Item], cacheDate: Date?)
    }

    private var region: String?
    private var request: UUID?
    private var loadedAt: Date?
    private var content: Content = .loading

    func content(for region: String) -> Content {
        self.region == region ? content : .loading
    }

    mutating func start(region: String) -> UUID {
        let id = UUID()
        request = id
        if self.region != region {
            self.region = region
            content = .loading
            loadedAt = nil
        } else if case .failed = content {
            content = .loading
        }
        return id
    }

    mutating func complete(_ id: UUID, items: [Item], cacheDate: Date?) {
        guard request == id else { return }
        loadedAt = cacheDate ?? .now
        content = .ready(items, cacheDate: cacheDate)
    }

    mutating func fail(_ id: UUID) {
        guard request == id else { return }
        if case .ready(let items, _) = content {
            content = .ready(items, cacheDate: loadedAt)
        } else {
            content = .failed
        }
    }
}
