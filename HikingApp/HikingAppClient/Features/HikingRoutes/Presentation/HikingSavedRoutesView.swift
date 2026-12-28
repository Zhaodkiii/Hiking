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
            Picker(L10n.ui("线路列表"), selection: $section) {
                ForEach(Section.allCases, id: \.self) { value in
                    Text(L10n.ui(value.rawValue)).tag(value)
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
        .navigationTitle(section == .downloads ? L10n.ui("离线下载") : L10n.ui(section.rawValue))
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

    private enum Order: String, CaseIterable {
        case recent = "最近下载"
        case size = "占用空间"
        case version = "版本号"
    }

    @State private var order = Order.recent
    @State private var sizes: [HikingOfflineRouteKey: Int64] = [:]
    @State private var cancelling: HikingPublishedRoute?
    @State private var removalFailure: String?

    private var downloads: some View {
        let packages = offline.packages(server: api.baseURL).sorted { left, right in
            switch order {
            case .recent: return left.downloadedAt > right.downloadedAt
            case .size: return sizes[left.id, default: 0] > sizes[right.id, default: 0]
            case .version: return left.id.versionNo > right.id.versionNo
            }
        }
        let partials = offline.partials(server: api.baseURL)
        return Group {
            if packages.isEmpty && partials.isEmpty {
                ContentUnavailableView(L10n.ui("还没有下载线路"), systemImage: "arrow.down.circle",
                                       description: Text(L10n.ui("在线路详情下载指定版本，断网后可从这里打开。")))
            } else {
                List {
                    if !partials.isEmpty {
                        SwiftUI.Section(L10n.ui("下载与修复任务")) {
                            ForEach(partials, id: \.versionId) { route in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(L10n.ui("{1} · 第 {2} 版", "\(route.title)", "\(route.versionNo)")).font(.headline)
                                    HikingRouteSaveActions(route: route, api: api, repair: true, resuming: true)
                                    if offline.progress(for: route, server: api.baseURL) == nil {
                                        Button(L10n.ui("取消并移除未完成的下载"), role: .destructive) { cancelling = route }
                                            .buttonStyle(.borderless)
                                    }
                                    if let removalFailure { Text(removalFailure).font(.footnote) }
                                }
                            }
                        }
                    }
                    if !packages.isEmpty {
                        Picker(L10n.ui("排序"), selection: $order) {
                            ForEach(Order.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
                        }
                        ForEach(packages) { package in
                            NavigationLink {
                                HikingOfflineRouteView(api: api, package: package, selectRoute: selectRoute)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HikingPublicRouteRow(route: package.route)
                                    Text(L10n.ui("第 {1} 版 · ", "\(package.id.versionNo)") + package.downloadedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let size = sizes[package.id] {
                                        Text(L10n.ui("本机占用 {1}", "\(size.formatted(.byteCount(style: .file)))"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    if offline.damaged.contains(package.id) {
                                        Label(L10n.ui("需修复"), systemImage: "exclamationmark.triangle")
                                    }
                                }
                            }
                        }
                    }
                }
                .task(id: packages.map(\.id).sorted { $0.versionID.uuidString < $1.versionID.uuidString }) {
                    for package in packages {
                        let url = package.directory
                        let size = await Task.detached(priority: .utility) { HikingOfflinePolicy.bytes(in: url) }.value
                        guard !Task.isCancelled else { return }
                        sizes[package.id] = size
                    }
                }
                .confirmationDialog(L10n.ui("取消此下载？"), isPresented: Binding(
                    get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }
                ), presenting: cancelling) { route in
                    Button(L10n.ui("移除未完成的下载"), role: .destructive) {
                        do {
                            try offline.cancelPartial(route, server: api.baseURL)
                            removalFailure = nil
                        } catch { removalFailure = error.localizedDescription }
                    }
                } message: { _ in Text(L10n.ui("只移除暂存分块，已下载版本和活动记录会保留。")) }
            }
        }
    }

    private var favoritesList: some View {
        Group {
            if api.accountID == nil {
                ContentUnavailableView(L10n.ui("登录后查看收藏"), systemImage: "bookmark",
                                       description: Text(L10n.ui("已下载的公开线路可以在本机离线查看。")))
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
                            Label(L10n.ui("该收藏线路已不可用"), systemImage: "slash.circle")
                                .swipeActions {
                                    Button(L10n.ui("取消收藏"), role: .destructive) {
                                        Task { await removeFavorite(item) }
                                    }
                                }
                                .accessibilityAction(named: Text(L10n.ui("取消收藏"))) {
                                    Task { await removeFavorite(item) }
                                }
                        }
                    }
                    if let cursor {
                        Button(L10n.ui("加载更多")) { Task { await loadFavorites(after: cursor) } }
                            .disabled(loading)
                    }
                    if let error {
                        Text(error).foregroundStyle(.secondary)
                        Button(L10n.ui("重新加载")) { Task { await loadFavorites() } }
                    } else if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if didLoadFavorites && favorites.isEmpty {
                        ContentUnavailableView(L10n.ui("还没有收藏"), systemImage: "bookmark",
                                               description: Text(L10n.ui("在线路详情收藏，方便下次查找。")))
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
    var resuming = false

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
                            Text(L10n.ui("线路数据"))
                            Text(L10n.ui("轨迹、点位和照片缩略图"))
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
                Text(L10n.ui("线路包保存轨迹、点位和附带的缩略图。下载后可单独导入本机栅格底图。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let error = HikingOfflineRouteKey(route: route).flatMap({ offline.issues[$0] }) ?? error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(L10n.ui("下载第 {1} 版", "\(route.versionNo)"), isPresented: $showsConfirmation, titleVisibility: .visible) {
            if let prepared {
                Button(L10n.ui("仅 Wi-Fi 下载")) {
                    Task { await download(prepared, allowCellular: false) }
                }
                Button(L10n.ui("本次允许使用蜂窝网络")) {
                    Task { await download(prepared, allowCellular: true) }
                }
            }
            Button(L10n.ui("取消"), role: .cancel) { prepared = nil }
        } message: {
            if let prepared {
                Text(L10n.ui("线路包 {1}，还需下载 {2} 个文件，预计 {3}。需预留约 {4} 工作空间。底图需单独导入。", "\(prepared.downloadBytes.formatted(.byteCount(style: .file)))", "\(prepared.missingCount)", "\(prepared.bytesToTransfer.formatted(.byteCount(style: .file)))", "\(prepared.peak.formatted(.byteCount(style: .file)))"))
            }
        }
    }

    @ViewBuilder
    private var packageAction: some View {
        if let progress = offline.progress(for: route, server: api.baseURL) {
            ProgressView(value: progress.fraction) {
                Text(inline ? L10n.ui("正在下载") : L10n.ui("正在下载第 {1} 版", "\(route.versionNo)"))
            } currentValueLabel: {
                Text(progress.fraction, format: .percent.precision(.fractionLength(0)))
            }
            .font(.footnote)
            .frame(maxWidth: inline ? 120 : .infinity)
            Button(L10n.ui("暂停")) { offline.pause(route, server: api.baseURL) }
                .accessibilityLabel(L10n.ui("暂停线路下载"))
        } else if offline.isWaiting(route, server: api.baseURL) {
            Button(L10n.ui("停止自动继续")) { offline.pause(route, server: api.baseURL) }
        } else if !repair, let package = offline.downloaded(route, server: api.baseURL) {
            NavigationLink {
                HikingOfflineRouteView(api: api, package: package, selectRoute: selectRoute)
            } label: {
                packageLabel(L10n.ui("打开已下载线路"), shortTitle: L10n.ui("打开"), symbol: "checkmark.circle")
            }
            .accessibilityIdentifier("hikingRoute.openDownloaded")
        } else if preparing {
            if inline {
                ProgressView().accessibilityLabel(L10n.ui("正在读取线路包"))
            } else {
                ProgressView(L10n.ui("正在读取线路包…"))
            }
        } else {
            Button {
                Task { await prepare() }
            } label: {
                packageLabel(resuming ? L10n.ui("继续下载") : repair ? L10n.ui("检查并修复线路包") : L10n.ui("下载第 {1} 版", "\(route.versionNo)"),
                             shortTitle: L10n.ui("下载"), symbol: "arrow.down.circle")
            }
            .accessibilityIdentifier("hikingRoute.download")
        }
    }

    @ViewBuilder
    private func packageLabel(_ title: String, shortTitle: String, symbol: String) -> some View {
        if inline {
            Text(shortTitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HikingDiscoveryStyle.forest)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(HikingDiscoveryStyle.muted, in: .capsule)
                .frame(minWidth: 44, minHeight: 44)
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

    private func download(_ value: HikingOfflineRouteStore.Prepared, allowCellular: Bool) async {
        defer { prepared = nil }
        do {
            try await offline.download(value, api: api, allowCellular: allowCellular)
            error = nil
        } catch {
            self.error = offline.isWaiting(route, server: api.baseURL) ? nil : error.localizedDescription
        }
    }
}
