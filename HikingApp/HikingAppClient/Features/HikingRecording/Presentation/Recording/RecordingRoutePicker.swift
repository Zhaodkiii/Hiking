import MapKit
import SwiftUI

private enum RecordingRouteSource {
    case published(HikingPublishedRoute)
    case offline(HikingDownloadedRoute)
    case history(HikingSavedRecord)
    case imported(HikingGPXFiles.Entry)
}

private struct RecordingRouteOption: Identifiable {
    let id: String
    let title: String
    let source: RecordingRouteSource
    var local: Bool {
        if case .published = source { return false }
        return true
    }
    let meters: Double
    let climb: Double?
    let proximity: String?
    let summary: String
    let preview: HikingGeometry?
    let distance: Double?
    let unavailable: String?

    init(id: String, title: String, source: RecordingRouteSource, meters: Double, origin: String?,
         lines: [[CLLocationCoordinate2D]], from fix: CLLocation?, startDistance: Double? = nil,
         unavailable: String? = nil) {
        self.id = id
        self.title = title
        self.source = source
        self.unavailable = unavailable
        preview = lines.isEmpty ? nil : HikingGeometry.preview(lines)
        distance = fix.flatMap { HikingRouteProximity.meters(from: $0.coordinate, to: lines) }
        proximity = distance.map { L10n.ui("距线路 ") + RecordingRouteDistance.text($0) }
            ?? startDistance.map { L10n.ui("距起点 ") + RecordingRouteDistance.text($0) }
        let ascent: Double?
        switch source {
        case .published(let route): ascent = route.ascentM
        case .offline(let package): ascent = package.route.ascentM
        case .history(let record): ascent = record.hasElevation ? record.ascentMeters : nil
        case .imported(let entry): ascent = entry.summary?.ascent
        }
        self.meters = meters
        self.climb = ascent
        let climb = ascent.map { L10n.ui("爬升 ") + RecordingRouteDistance.text($0) }
        summary = [origin, RecordingRouteDistance.text(meters), climb].compactMap { $0 }.joined(separator: " · ")
    }

    static func published(_ route: HikingPublishedRoute, from fix: CLLocation?, package: HikingDownloadedRoute? = nil) -> Self {
        var warning: String?
        if route.demo == true { warning = L10n.ui("示意线路，不能用于跟线") }
        else if HikingOfflineRouteKey(route: route) == nil { warning = L10n.ui("版本信息不完整") }
        else if route.geometryObject == nil && route.geometry?.hasValidReferenceGeometry == false { warning = L10n.ui("无有效轨迹") }
        return Self(id: route.versionId, title: route.title,
                    source: package.map(RecordingRouteSource.offline) ?? .published(route),
                    meters: route.distanceM, origin: package != nil ? L10n.ui("已下载") : nil,
                    lines: warning == nil ? route.geometry?.lines ?? [] : [], from: fix,
                    startDistance: route.startDistanceM, unavailable: warning)
    }
}

private enum RecordingRoutePreview {
    case published(HikingPublishedRoute)
    case history(HikingSavedRecord, [[CLLocationCoordinate2D]])
    case imported(HikingPublishedReference)

    var lines: [[CLLocationCoordinate2D]] {
        switch self {
        case .published(let route): route.geometry?.lines ?? []
        case .history(_, let lines): lines
        case .imported(let reference): reference.geometry.lines
        }
    }
}

struct RecordingRoutePicker: View {
    @ObservedObject var session: HikingRecordingSession
    let api: DestinationAPI?
    let onClose: () -> Void
    var onOverview: (() -> Void)? = nil
    var onPreview: (([[CLLocationCoordinate2D]]) -> Void)? = nil

    private enum Source: String, CaseIterable { case nearby = "附近", downloads = "已下载", mine = "我的" }
    @State private var source = Source.nearby
    @State private var expandedSheet = false
    @State private var expandedSearch = false
    @State private var reversed = false
    @State private var search = ""
    @State private var retry = 0
    @State private var options: [RecordingRouteOption] = []
    @State private var loading = false
    @State private var waitingForFix = false
    @State private var notice: String?
    @State private var selection: RecordingRouteOption?
    @State private var previewRequest = UUID()
    @State private var preview: RecordingRoutePreview?
    @State private var previewLines: [[CLLocationCoordinate2D]] = []
    @State private var error: String?
    @State private var choosingDirection = false
    @State private var changing = false
    @State private var stopping = false
    @State private var departure: Departure?
    @State private var copyStart: String?

    private struct Departure {
        let start: CLLocationCoordinate2D
        let reversed: Bool
        let message: String
    }
    @FocusState private var searching: Bool

    private var files: HikingGPXFiles {
        HikingGPXFiles.library(owner: api?.accountID)
    }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var managing: Bool { session.mapReferenceID != nil && !changing }
    private var requestKey: String {
        "\(source.rawValue)•\(query)•\(retry)•\(files.folder)•\(api?.baseURL.absoluteString ?? "")•\(managing)"
    }

    static let previewHeight: CGFloat = 298
    private var compactSheet: PresentationDetent {
        .height(selection == nil ? (managing ? 375 : 412) : Self.previewHeight)
    }

    private var title: String {
        if managing { return session.recordingRouteName }
        return selection?.title ?? (changing ? L10n.ui("更换线路") : L10n.ui("选择线路"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                if selection != nil || changing {
                    Button(L10n.ui("返回"), systemImage: "chevron.left") {
                        if selection != nil { clearSelection() } else { changing = false }
                    }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                Text(title).font(.title2.bold()).lineLimit(2)
                    .foregroundStyle(HikingDiscoveryStyle.forest).accessibilityAddTraits(.isHeader)
                Spacer()
                if !managing && selection == nil {
                    Button(L10n.ui("搜索"), systemImage: "magnifyingglass") {
                        expandedSearch.toggle()
                        if !expandedSearch { search = "" }
                    }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                Button(L10n.ui("关闭"), systemImage: "xmark") { onClose() }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    .accessibilityIdentifier("recording.route.close")
            }
            if managing {
                management
            } else if let selection {
                if preview != nil {
                    previewPanel(selection)
                } else if error == nil {
                    ProgressView(L10n.ui("正在校验线路…")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Button(L10n.ui("重新加载")) { error = nil; previewRequest = UUID() }
                }
            } else {
                searchControls
                if let notice {
                    HStack {
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.ui("重试")) { retry += 1 }.font(.footnote.bold())
                    }
                }
                candidates
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8)
        .tint(HikingDiscoveryStyle.forest)
        .presentationDetents([compactSheet, .large], selection: Binding(
            get: { expandedSheet ? .large : compactSheet },
            set: { expandedSheet = $0 == .large }
        ))
        .onChange(of: selection?.id) { expandedSheet = false }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemBackground))
        .onChange(of: session.location?.timestamp) {
            if source == .nearby, !managing, selection == nil, query.isEmpty,
               waitingForFix, session.reliableRecordingFix(at: .now) != nil {
                waitingForFix = false
                retry += 1
            }
        }
        .task(id: requestKey) {
            clearSelection()
            guard !managing else { return }
            await load()
        }
        .task(id: previewRequest) {
            if let selection { await prepare(selection) }
        }
        .onDisappear { clearSelection() }
        .alert(L10n.ui("结束跟线？"), isPresented: $stopping) {
            Button(L10n.ui("取消"), role: .cancel) {}
            Button(L10n.ui("结束跟线"), role: .destructive) {
                do { try session.applySavedReference(nil); onClose() }
                catch { self.error = error.localizedDescription }
            }
        } message: {
            Text(session.phase == .paused ? L10n.ui("仅移除参考线路，本次记录将保持暂停。") : L10n.ui("仅移除参考线路，徒步记录将继续。"))
        }
        .alert(L10n.ui("尚未到达线路"), isPresented: Binding(get: { departure != nil }, set: { if !$0 { departure = nil } }),
               presenting: departure) { trip in
            Button(L10n.ui("前往起点")) { openMaps(trip.start) }
            Button(L10n.ui("直接跟线")) { apply(reversed: trip.reversed) }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: { trip in Text(trip.message) }
        .alert(L10n.ui("无法打开地图"), isPresented: Binding(get: { copyStart != nil }, set: { if !$0 { copyStart = nil } }),
               presenting: copyStart) { coordinates in
            Button(L10n.ui("复制起点坐标")) { UIPasteboard.general.string = coordinates }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: { Text(L10n.ui("起点坐标（WGS84）\n") + $0) }
        .confirmationDialog(L10n.ui("当前位置接近多个路段，请确认跟线方向"), isPresented: $choosingDirection,
                            titleVisibility: .visible) {
            Button(L10n.ui("按原方向")) { checkDeparture(reversed: false) }
            Button(L10n.ui("反向跟线")) { checkDeparture(reversed: true) }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: {
            Text(L10n.ui("暂时无法确定所在路段，定位明确后再显示剩余距离。"))
        }
    }

    private func metric(_ value: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            Text(value).font(.headline).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }

    private func previewPanel(_ item: RecordingRouteOption) -> some View {
        let start = reversed ? previewLines.last?.last : previewLines.first?.first
        return ScrollView {
            VStack(spacing: 16) {
                HStack {
                    metric(RecordingRouteDistance.text(item.meters), L10n.ui("距离"))
                    Divider()
                    metric(item.climb.map(RecordingRouteDistance.text) ?? "—", L10n.ui("爬升"))
                    Divider()
                    metric(L10n.ui(HikingReferencePath.shapeLabel(previewLines)), L10n.ui("类型"))
                }.padding(.top, 6)
                Divider()
                HStack {
                    if let fix = session.reliableRecordingFix(at: .now), let start {
                        Text(L10n.ui("距起点 ") + RecordingRouteDistance.text(fix.distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))))
                    } else {
                        Text(L10n.ui("等待准确定位")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        reversed.toggle()
                        onPreview?(HikingReferencePath.oriented(previewLines, reversed: reversed))
                    } label: {
                        Label(reversed ? L10n.ui("恢复原方向") : L10n.ui("反向"), systemImage: "arrow.left.arrow.right")
                            .frame(minHeight: 44)
                    }.accessibilityIdentifier("recording.route.preview.reverse")
                }.font(.subheadline)
                Button(action: confirm) {
                    Text(changing ? L10n.ui("确认更换线路") : L10n.ui("开始跟线")).font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .accessibilityIdentifier("recording.route.confirm")
            }
        }
    }

    private var management: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let progress = session.recordingRouteProgress(at: .now) {
                    HStack {
                        Text((progress.segmented ? L10n.ui("本段进度 ") : L10n.ui("线路进度 ")) + RecordingRouteDistance.text(progress.along))
                        Spacer()
                        Text(L10n.ui("剩余 ") + RecordingRouteDistance.text(progress.remaining))
                    }.font(.subheadline).monospacedDigit()
                    ProgressView(value: progress.fraction).padding(.bottom, 8)
                } else {
                    Text(session.referenceReversed ? L10n.ui("反向跟线") : L10n.ui("按原方向跟线")).foregroundStyle(.secondary)
                }
                if let onOverview {
                    action(L10n.ui("查看全线"), symbol: "map", id: "overview") { onClose(); onOverview() }
                }
                Divider()
                action(session.referenceReversed ? L10n.ui("恢复原方向") : L10n.ui("反向跟线"), symbol: "arrow.triangle.2.circlepath", id: "reverse") {
                    do { try session.reverseReference(); onClose() } catch { self.error = error.localizedDescription }
                }
                Divider()
                action(L10n.ui("更换线路"), symbol: "arrow.triangle.swap", id: "change") { changing = true }
                Divider()
                Button(L10n.ui("结束跟线"), role: .destructive) { stopping = true }
                    .foregroundStyle(.red).frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("recording.route.stop")
                Text(session.phase == .paused ? L10n.ui("徒步记录将保持暂停") : L10n.ui("仅移除参考线路，保留徒步记录"))
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
    }

    private func action(_ name: String, symbol: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack {
                Image(systemName: symbol).foregroundStyle(HikingDiscoveryStyle.forest).frame(width: 28)
                Text(name)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .foregroundStyle(Color.primary)
        .accessibilityIdentifier("recording.route." + id)
    }

    private var searchControls: some View {
        VStack(spacing: 10) {
            if expandedSearch {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L10n.ui("搜索线路名称、地点"), text: $search)
                        .focused($searching).submitLabel(.search)
                        .onAppear { searching = true }
                        .onSubmit { searching = false }
                    if !search.isEmpty {
                        Button(L10n.ui("清除"), systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(.quaternary, in: .rect(cornerRadius: 12))
            }
            Picker(L10n.ui("线路来源"), selection: $source) {
                ForEach(Source.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var candidates: some View {
        ScrollView {
            LazyVStack(spacing: 5) {
                if loading { ProgressView().controlSize(.small) }
                if options.isEmpty && !loading && notice == nil {
                    Text(query.isEmpty ? L10n.ui("暂无可用线路") : L10n.ui("没有匹配的线路"))
                        .font(.subheadline).foregroundStyle(.secondary).padding(.top, 12)
                }
                ForEach(options) { option in
                    Button {
                        guard option.unavailable == nil else { return }
                        searching = false
                        selection = option
                        previewRequest = UUID()
                    } label: {
                        HStack(spacing: 10) {
                            HikingTrailThumbnail(geometry: option.preview, color: HikingDiscoveryStyle.forest,
                                                 size: CGSize(width: 60, height: 54))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(option.title).font(.headline).lineLimit(2)
                                Text(option.summary).font(.footnote).foregroundStyle(.secondary)
                                if let proximity = option.proximity, option.unavailable == nil {
                                    Text(proximity).font(.caption).foregroundStyle(.secondary)
                                }
                                if let reason = option.unavailable {
                                    Text(reason).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: option.unavailable != nil ? "info.circle" : "chevron.right")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }.frame(minHeight: 78).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(option.unavailable != nil)
                    .accessibilityIdentifier("recording.route.option." + option.id)
                    if option.id != options.last?.id { Divider().padding(.leading, 70) }
                }
            }
        }.scrollDismissesKeyboard(.interactively)
    }

    private func clearSelection() {
        previewRequest = UUID()
        selection = nil
        reversed = false
        preview = nil
        previewLines = []
        error = nil
        choosingDirection = false
        onPreview?([])
    }

    private func load() async {
        loading = true
        notice = nil
        options = []
        defer { if !Task.isCancelled { loading = false } }
        let fix = session.reliableRecordingFix(at: .now)
        let term = query
        waitingForFix = fix == nil && term.isEmpty
        func matches(_ text: String) -> Bool { term.isEmpty || text.localizedCaseInsensitiveContains(term) }
        var results = [RecordingRouteOption]()
        let downloads = api.map { HikingOfflineRouteStore.shared.packages(server: $0.baseURL) } ?? []
        if source == .downloads {
            for package in downloads {
                let route = package.route
                if matches(route.title + (route.destinationName ?? "")) {
                    results.append(.published(route, from: fix, package: package))
                }
            }
        }
        if source == .mine {
            if let store = session.store {
                let history = (try? store.records()) ?? []
                for record in history {
                    let title = L10n.ui(record.activity) + " · " + record.startedAt.formatted(.dateTime.month().day().hour().minute())
                    guard matches(title) else { continue }
                    let lines = (try? store.segments(for: record.id)) ?? []
                    results.append(.init(id: record.id, title: title, source: .history(record), meters: record.distanceMeters,
                                         origin: L10n.ui("记录"), lines: lines, from: fix,
                                         unavailable: HikingReferencePath.isUsable(lines) ? nil : L10n.ui("没有有效的连续轨迹")))
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                }
            }
            do {
                for entry in try await files.refreshedEntries() where matches(entry.name) {
                    let lines = entry.summary?.lines.map { line in
                        line.map { HikingCoordinates.wgs84($0, from: entry.system) }
                    } ?? []
                    results.append(.init(id: entry.id.uuidString, title: entry.name, source: .imported(entry),
                                         meters: entry.summary?.distance ?? 0, origin: entry.summary?.origin ?? "GPX",
                                         lines: lines, from: fix,
                                         unavailable: entry.summary != nil && lines.isEmpty ? L10n.ui("文件没有连续轨迹") : nil))
                }
            } catch { notice = L10n.ui("部分导入文件无法读取") }
        }

        func availableRoute(_ route: HikingPublishedRoute) -> RecordingRouteOption {
            if let package = downloads.first(where: { $0.route.versionId == route.versionId }) {
                return .published(package.route, from: fix, package: package)
            }
            return .published(route, from: fix)
        }

        func sorted(_ values: [RecordingRouteOption]) -> [RecordingRouteOption] {
            values.sorted { first, second in
                if (first.unavailable == nil) != (second.unavailable == nil) { return first.unavailable == nil }
                if source == .mine && first.local != second.local { return first.local }
                return (first.distance ?? .infinity) < (second.distance ?? .infinity)
            }
        }
        // Local choices remain immediately selectable while a slower request is in flight.
        options = sorted(results)
        guard let api else {
            if source == .nearby { notice = L10n.ui("可从“我的”选择本地轨迹。") }
            return
        }
        if source == .mine, api.accountID != nil {
            do {
                let favorites = try await api.favorites()
                try Task.checkCancellation()
                var known = Set(results.map(\.id))
                for item in favorites.items where item.available {
                    guard let route = item.route, matches(route.title + (route.destinationName ?? "")),
                          known.insert(route.versionId).inserted else { continue }
                    results.append(availableRoute(route))
                }
                options = sorted(results)
            } catch {
                if !Task.isCancelled { notice = L10n.ui("收藏暂不可用，可使用本地轨迹。") }
            }
            return
        }
        guard source == .nearby else { return }
        guard !term.isEmpty || fix != nil else {
            notice = L10n.ui("定位暂不可用，可搜索地点或切换到已下载、我的。")
            return
        }
        do {
            let page: HikingPage<HikingPublishedRoute>
            if !term.isEmpty {
                try await Task.sleep(for: .milliseconds(260))
                page = try await api.homeRoutes(query: term, limit: 30)
            } else if let fix {
                page = try await api.nearbyRoutes(center: fix.coordinate, difficulty: "", maxDistance: nil,
                                                  maxDuration: nil, maxAscent: nil, cursor: nil)
            } else { return }
            try Task.checkCancellation()
            var known = Set(results.map(\.id))
            for route in page.items where known.insert(route.versionId).inserted {
                results.append(availableRoute(route))
            }
            options = sorted(results)
        } catch {
            if !Task.isCancelled { notice = L10n.ui("公开线路暂时无法加载，仍可使用本地线路。") }
        }
    }

    private func prepare(_ choice: RecordingRouteOption) async {
        do {
            let value: RecordingRoutePreview
            switch choice.source {
            case .history(let record):
                guard let store = session.store, try !store.records(matching: record.id).isEmpty else {
                    throw TrackStoreError(message: L10n.ui("记录已删除或当前账号无权使用。"))
                }
                value = .history(record, try store.segments(for: record.id))
            case .imported(let entry):
                let source = try await HikingGPXFiles.open(files.original(entry), entry: entry)
                let document = try await source.document.normalized(system: entry.system,
                                                                    routesOnly: source.document.tracks.isEmpty)
                value = .imported(try document.reference(name: entry.name))
            case .offline(let package):
                let content = try await HikingOfflineRouteStore.shared.open(package)
                value = .published(content.route)
            case .published(let item):
                guard let api else { throw TrackStoreError(message: L10n.ui("无法访问公开线路。")) }
                var cachedAt: Date?
                let full = try await api.routeVersion(item.versionId) { cachedAt = $0 }
                guard cachedAt == nil else { throw TrackStoreError(message: L10n.ui("无法在线校验版本，请改选已下载的线路。")) }
                guard full.id == item.id, full.versionId == item.versionId, full.versionNo == item.versionNo else {
                    throw TrackStoreError(message: L10n.ui("版本已变化，请重新选择。"))
                }
                value = .published(full)
            }
            try Task.checkCancellation()
            if case .published(let route) = value {
                guard route.demo != true, route.geometry?.hasValidReferenceGeometry == true else {
                    throw TrackStoreError(message: route.demo == true ? L10n.ui("示意线路，不能用于跟线。") : L10n.ui("没有有效的连续轨迹。"))
                }
            }
            let lines = value.lines
            guard HikingReferencePath.isUsable(lines) else { throw TrackStoreError(message: L10n.ui("没有有效的连续轨迹。")) }
            guard selection?.id == choice.id else { return }
            previewLines = lines
            preview = value
            onPreview?(lines)
        } catch {
            guard !Task.isCancelled, selection?.id == choice.id else { return }
            self.error = error.localizedDescription
        }
    }

    private func confirm() {
        guard preview != nil else { return }
        if let location = session.reliableRecordingFix(at: .now),
           HikingReferencePath(lines: previewLines).isAmbiguous(at: location) {
            choosingDirection = true
        } else {
            checkDeparture(reversed: reversed)
        }
    }

    private func openMaps(_ start: CLLocationCoordinate2D) {
        let point = HikingCoordinates.mapPoint(start)
        let item = MKMapItem(location: CLLocation(latitude: point.latitude, longitude: point.longitude), address: nil)
        item.name = L10n.ui("线路起点")
        if !item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault]) {
            copyStart = String(format: "%.6f, %.6f", start.latitude, start.longitude)
        }
    }

    private func checkDeparture(reversed: Bool) {
        guard preview != nil else { return }
        let lines = HikingReferencePath.oriented(previewLines, reversed: reversed)
        if let fix = session.reliableRecordingFix(at: .now),
           let start = lines.first(where: { $0.count > 1 })?.first {
            let near = HikingReferenceDeviation(segments: lines).distance(to: fix.coordinate)
            if near.isFinite && near > HikingReferenceDeviation.arrivalRadius {
                let distance = fix.distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude))
                let message = L10n.ui("距起点约 ") + RecordingRouteDistance.text(distance)
                    + L10n.ui("，距线路最近处约 ") + RecordingRouteDistance.text(near)
                    + L10n.ui("（直线距离）。直接跟线将在到达线路后开启偏航提醒。")
                departure = Departure(start: start, reversed: reversed, message: message)
                return
            }
        }
        apply(reversed: reversed)
    }

    private func apply(reversed: Bool) {
        guard let preview else { return }
        do {
            switch preview {
            case .history(let record, _):
                try session.applySavedReference(record, reversed: reversed)
            case .imported(let route):
                try session.selectGPXReference(route, reversed: reversed)
            case .published(let route):
                guard session.selectPublishedReference(route, reversed: reversed) else {
                    throw TrackStoreError(message: L10n.ui("无法设置线路，请检查版本、权限和本机空间。"))
                }
            }
            clearSelection()
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}
