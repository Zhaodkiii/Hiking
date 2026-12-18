import SwiftUI

struct HikingSavedRoutesView: View {
    let api: DestinationAPI
    var selectRoute: ((HikingPublishedRoute) -> Void)?

    @ObservedObject private var offline = HikingOfflineRouteStore.shared
    @State private var section = Section.downloads
    @State private var favorites: [HikingRouteFavorite] = []
    @State private var cursor: String?
    @State private var error: String?
    @State private var loading = false
    @State private var didLoadFavorites = false

    init(api: DestinationAPI, selectRoute: ((HikingPublishedRoute) -> Void)? = nil, showFavorites: Bool = false) {
        self.api = api
        self.selectRoute = selectRoute
        _section = State(initialValue: showFavorites ? .favorites : .downloads)
    }

    private enum Section: String, CaseIterable {
        case downloads = "已下载"
        case favorites = "收藏线路"
        case places = "收藏地点"
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("线路列表", selection: $section) {
                ForEach(Section.allCases, id: \.self) { value in
                    Text(value.rawValue).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            switch section {
            case .downloads: downloads
            case .favorites: favoritesList
            case .places: HikingDestinationDetailSavedList(api: api, selectRoute: selectRoute)
            }
        }
        .navigationTitle(section == .downloads ? "离线下载" : section.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: section) {
            if section == .favorites, api.accountID != nil { await loadFavorites() }
        }
        .onChange(of: api.accountID) {
            favorites = []
            cursor = nil
            error = nil
            didLoadFavorites = false
            if section == .favorites, api.accountID != nil { Task { await loadFavorites() } }
        }
    }

    private var downloads: some View {
        let packages = offline.packages(server: api.baseURL)
        return Group {
            if packages.isEmpty {
                ContentUnavailableView("还没有下载线路", systemImage: "arrow.down.circle",
                                       description: Text("在线路详情下载指定版本，断网后可从这里打开。"))
            } else {
                List(packages) { package in
                    NavigationLink {
                        HikingOfflineRouteView(api: api, package: package, selectRoute: selectRoute)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HikingPublicRouteRow(route: package.route)
                            Text("下载于 " + package.downloadedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var favoritesList: some View {
        Group {
            if api.accountID == nil {
                ContentUnavailableView("登录后查看收藏", systemImage: "bookmark",
                                       description: Text("已下载的公开线路可以在本机离线查看。"))
            } else {
                List {
                    ForEach(favorites) { item in
                        if let route = item.route, item.available {
                            NavigationLink {
                                HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                            } label: {
                                HikingPublicRouteRow(route: route)
                            }
                        } else {
                            Label("该收藏线路已不可用", systemImage: "slash.circle")
                                .swipeActions {
                                    Button("取消收藏", role: .destructive) {
                                        Task { await removeFavorite(item) }
                                    }
                                }
                                .accessibilityAction(named: Text("取消收藏")) {
                                    Task { await removeFavorite(item) }
                                }
                        }
                    }
                    if let cursor {
                        Button("加载更多") { Task { await loadFavorites(after: cursor) } }
                            .disabled(loading)
                    }
                    if let error {
                        Text(error).foregroundStyle(.secondary)
                        Button("重新加载") { Task { await loadFavorites() } }
                    } else if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if didLoadFavorites && favorites.isEmpty {
                        ContentUnavailableView("还没有收藏", systemImage: "bookmark",
                                               description: Text("在线路详情收藏，方便下次查找。"))
                            .listRowBackground(Color.clear)
                    }
                }
                .refreshable { await loadFavorites() }
            }
        }
    }

    private func loadFavorites(after cursor: String? = nil) async {
        loading = true
        defer { loading = false }
        do {
            let page = try await api.favorites(cursor: cursor)
            try Task.checkCancellation()
            let prior = cursor == nil ? [] : favorites
            let ids = Set(prior.map(\.id))
            favorites = prior + page.items.filter { !ids.contains($0.id) }
            self.cursor = page.nextCursor
            error = nil
            didLoadFavorites = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func removeFavorite(_ item: HikingRouteFavorite) async {
        do {
            try await api.setFavorite(false, routeID: item.routeId)
            favorites.removeAll { $0.id == item.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct HikingRouteSaveActions: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    var repair = false
    var inline = false

    @ObservedObject private var offline = HikingOfflineRouteStore.shared
    @State private var preparing = false
    @State private var prepared: HikingOfflineRouteStore.Prepared?
    @State private var showsConfirmation = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if inline {
                HStack(spacing: 12) {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("线路包")
                            Text("第 \(route.versionNo) 版 · 轨迹、点位和缩略图")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "arrow.down.circle").frame(width: 24)
                    }
                    Spacer(minLength: 0)
                    packageAction.buttonStyle(.plain)
                }
            } else {
                packageAction.buttonStyle(.bordered)
                Text("线路包保存轨迹、点位和附带的缩略图。下载后可单独导入本机栅格底图。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("下载第 \(route.versionNo) 版", isPresented: $showsConfirmation, titleVisibility: .visible) {
            if let prepared {
                Button("下载（\(prepared.downloadBytes.formatted(.byteCount(style: .file)))）") {
                    Task { await download(prepared) }
                }
            }
            Button("取消", role: .cancel) { prepared = nil }
        } message: {
            Text("下载完成后，可从「离线下载」断网查看并作为徒步参考。")
        }
    }

    @ViewBuilder
    private var packageAction: some View {
        if let progress = offline.progress(for: route, server: api.baseURL) {
            ProgressView(value: progress.fraction) {
                Text(inline ? "正在下载" : "正在下载第 \(route.versionNo) 版")
            } currentValueLabel: {
                Text(progress.fraction, format: .percent.precision(.fractionLength(0)))
            }
            .font(.footnote)
            .frame(maxWidth: inline ? 120 : .infinity)
        } else if !repair, let package = offline.downloaded(route, server: api.baseURL) {
            NavigationLink {
                HikingOfflineRouteView(api: api, package: package, selectRoute: selectRoute)
            } label: {
                packageLabel("打开已下载线路", shortTitle: "打开", symbol: "checkmark.circle")
            }
            .accessibilityIdentifier("hikingRoute.openDownloaded")
        } else if preparing {
            if inline {
                ProgressView().accessibilityLabel("正在读取线路包")
            } else {
                ProgressView("正在读取线路包…")
            }
        } else {
            Button {
                Task { await prepare() }
            } label: {
                packageLabel(repair ? "重新下载线路包" : "下载第 \(route.versionNo) 版",
                             shortTitle: "下载", symbol: "arrow.down.circle")
            }
            .accessibilityIdentifier("hikingRoute.download")
        }
    }

    @ViewBuilder
    private func packageLabel(_ title: String, shortTitle: String, symbol: String) -> some View {
        if inline {
            Text(shortTitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
                .accessibilityLabel(title)
        } else {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    private func prepare() async {
        guard !preparing else { return }
        preparing = true
        error = nil
        defer { preparing = false }
        do {
            prepared = try await offline.prepare(route, api: api)
            showsConfirmation = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func download(_ value: HikingOfflineRouteStore.Prepared) async {
        defer { prepared = nil }
        do {
            try await offline.download(value, api: api)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
