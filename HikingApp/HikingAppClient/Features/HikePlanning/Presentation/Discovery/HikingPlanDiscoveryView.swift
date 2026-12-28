import SwiftUI
import MapKit

struct HikingPlanDiscoveryView: View {
    let api: DestinationAPI
    var initialDestination: HikingDestination?
    var initialRoute: HikingPublishedRoute?
    var initialRegion: String?
    var initialRegionName: String?

    @Environment(\.hikingPlanningActions) private var actions
    @State private var destination: HikingDestination?
    @State private var route: HikingPublishedRoute?
    @State private var generation = UUID()
    @State private var shownFilters: HikingPlanFilters?
    @State private var plans: [HikingPlan] = []
    @State private var cursor: String?
    @State private var filters = HikingPlanFilters()
    @State private var lastUpdated: Date?
    @State private var loading = true
    @State private var error: String?
    @State private var choosingDestination = false
    @State private var choosingRoute = false
    @State private var choosingDates = false
    @State private var seeded = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Button { choosingDestination = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "location.magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(HikingHomeColor.ink)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.ui("徒步目的地")).font(.caption).foregroundStyle(.secondary)
                            Text(destination?.name ?? route?.destinationName ?? (filters.region == nil ? nil : initialRegionName) ?? L10n.ui("全部目的地"))
                                .font(.title2.bold())
                        }
                        Spacer()
                        Image(systemName: "chevron.down").font(.subheadline.weight(.semibold))
                    }
                    .padding(16)
                    .background(HikingHomeColor.moss, in: .rect(cornerRadius: 18))
                }
                .buttonStyle(.plain)
                filterStrip
                HStack {
                    Text(L10n.ui("公开行程")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if filters != HikingPlanFilters() {
                        Button(L10n.ui("清空筛选")) {
                            destination = nil
                            route = nil
                            filters = HikingPlanFilters()
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                if let lastUpdated {
                    Label(L10n.ui("本地缓存 · 更新于 ") + lastUpdated.formatted(date: .abbreviated, time: .shortened),
                          systemImage: "clock.arrow.circlepath")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(departureDays, id: \.key) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group.title)
                            .font(.subheadline.bold())
                            .foregroundStyle(HikingHomeColor.ink)
                            .padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.items) { plan in
                            NavigationLink {
                                HikingPlanDetailView(api: api, planID: plan.id, onStart: actions.start, onSignIn: actions.signIn)
                            } label: {
                                HikingPlanDiscoveryCard(plan: plan, isCached: lastUpdated != nil)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                if loading && plans.isEmpty {
                    ProgressView(L10n.ui("正在查找同行…")).frame(maxWidth: .infinity).padding(.vertical, 36)
                } else if let error, !plans.isEmpty {
                    Button(error + L10n.ui(" · 重试")) { Task { await load(cursor: cursor) } }
                        .font(.footnote)
                } else if let error {
                    ContentUnavailableView {
                        Label(L10n.ui("行程加载失败"), systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button(L10n.ui("重试")) { Task { await load(cursor: plans.isEmpty ? nil : cursor) } }.buttonStyle(.bordered)
                    }
                } else if plans.isEmpty {
                    ContentUnavailableView {
                        Label(L10n.ui("暂无公开行程"), systemImage: "figure.2.arms.open")
                    } description: {
                        Text(filters == HikingPlanFilters() ? L10n.ui("可以发起行程，邀请伙伴一起出发。") : L10n.ui("可以更换目的地或放宽筛选条件。"))
                    } actions: {
                        createPlanLink.buttonStyle(.borderedProminent)
                            .tint(HikingHomeColor.pine)
                            .foregroundStyle(HikingHomeColor.cream)
                    }
                    .frame(maxWidth: .infinity)
                } else if !loading, let cursor {
                    Button(L10n.ui("加载更多")) { Task { await load(cursor: cursor) } }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(HikingHomeColor.paper)
        .tint(HikingHomeColor.ink)
        .navigationTitle(L10n.ui("找同行"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .primaryAction) { createPlanLink } }
        .task(id: filters) {
            if !seeded {
                seeded = true
                destination = initialDestination
                route = initialRoute
                filters.destinationId = initialDestination?.id ?? initialRoute?.destinationId
                filters.routeId = initialRoute?.id
                filters.region = initialRegion
            }
            await load()
        }
        .refreshable { await load() }
        .sheet(isPresented: $choosingDestination) {
            HikingPlanDestinationPicker(api: api, selectedID: filters.destinationId) { selection in
                if selection.id != filters.destinationId {
                    route = nil
                    filters.routeId = nil
                }
                destination = selection
                filters.destinationId = selection.id
            }
        }
        .sheet(isPresented: $choosingRoute) {
            if let destinationID = filters.destinationId {
                HikingPlanRoutePicker(api: api, destinationID: destinationID, selectedVersionID: route?.versionId) {
                    route = $0
                    filters.routeId = $0.id
                }
            }
        }
        .sheet(isPresented: $choosingDates) {
            HikingPlanDateFilterSheet(from: filters.from, until: filters.until) { from, until in
                filters.from = from
                filters.until = until
            }
        }
    }

    private var departureDays: [(key: String, title: String, items: [HikingPlan])] {
        // Group by the date at the trail, even when the device is in another time zone.
        var groups: [String: [HikingPlan]] = [:]
        var titles: [String: String] = [:]
        for plan in plans {
            let zone = plan.timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let key = plan.startsAt.map {
                let day = calendar.dateComponents([.year, .month, .day], from: $0)
                return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
            } ?? "~"
            groups[key, default: []].append(plan)
            if titles[key] == nil {
                let label = Date.FormatStyle(date: .omitted, time: .omitted, locale: .current, timeZone: zone)
                    .year().month().day().weekday(.wide)
                titles[key] = plan.startsAt?.formatted(label) ?? L10n.ui("日期待定")
            }
        }
        return groups.keys.sorted().map { ($0, titles[$0] ?? "", groups[$0] ?? []) }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button { choosingDates = true } label: {
                    chip(filters.from == nil ? L10n.ui("出发日期") : dateRangeLabel, icon: "calendar", active: filters.from != nil)
                }
                Button { choosingRoute = true } label: {
                    chip(route?.title ?? L10n.ui("线路"), icon: "point.topleft.down.to.point.bottomright.curvepath",
                         active: route != nil)
                }
                .disabled(filters.destinationId == nil)
                Menu {
                    Picker(L10n.ui("难度"), selection: $filters.difficulty) {
                        Text(L10n.ui("全部难度")).tag("")
                        ForEach(HikingRouteDifficulty.allCases) { item in Text(item.title).tag(item.rawValue) }
                    }
                } label: {
                    chip(HikingRouteDifficulty(rawValue: filters.difficulty)?.title ?? L10n.ui("难度"),
                         icon: "mountain.2", active: !filters.difficulty.isEmpty)
                }
                Button { filters.seatsAvailable.toggle() } label: {
                    chip(L10n.ui("有空位"), icon: filters.seatsAvailable ? "checkmark.circle.fill" : "person.2",
                         active: filters.seatsAvailable)
                }
                .accessibilityAddTraits(filters.seatsAvailable ? .isSelected : [])
            }
        }
        .scrollIndicators(.hidden)
        .buttonStyle(.plain)
    }

    private func chip(_ title: String, icon: String, active: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(active ? HikingHomeColor.ink : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(active ? HikingHomeColor.moss : HikingHomeColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? HikingHomeColor.ink : Color.secondary.opacity(0.25)))
            .frame(minHeight: 44)
    }

    private var createPlanLink: some View {
        NavigationLink {
            HikingPlanEditorView(api: api, initialRoute: route, initialDestination: destination)
        } label: {
            Label(L10n.ui("发起队伍"), systemImage: "plus")
        }
        .accessibilityIdentifier("hiking.plans.create")
    }

    private var dateRangeLabel: String {
        guard let from = filters.from, let until = filters.until else { return L10n.ui("不限") }
        let last = Calendar.current.date(byAdding: .day, value: -1, to: until) ?? until
        return "\(from.formatted(date: .abbreviated, time: .omitted)) – \(last.formatted(date: .abbreviated, time: .omitted))"
    }

    private func load(cursor next: String? = nil) async {
        if next != nil && loading { return }
        let requestFilters = filters
        let token = UUID()
        generation = token
        loading = true
        defer { if generation == token { loading = false } }
        error = nil
        if next == nil {
            cursor = nil
            if shownFilters != requestFilters { plans = []; lastUpdated = nil }
            shownFilters = requestFilters
        }
        let key = ["discover", filters.destinationId ?? "", filters.routeId ?? "", filters.region ?? "",
                   filters.from.map(HikingPlanDate.string) ?? "", filters.until.map(HikingPlanDate.string) ?? "",
                   filters.difficulty, String(filters.seatsAvailable)]
        do {
            let page: HikingPage<HikingPlan>
            if next == nil {
                page = try await api.planSnapshot(key).refresh { saved in
                    guard token == generation, requestFilters == filters, plans.isEmpty else { return }
                    plans = saved.items
                    lastUpdated = saved.savedAt
                } request: {
                    try await api.plans(requestFilters)
                } items: { $0.items }
            } else {
                page = try await api.plans(requestFilters, cursor: next)
            }
            guard !Task.isCancelled, token == generation, filters == requestFilters else { return }
            if next == nil { plans = [] }
            var seen = Set(plans.map(\.id))
            plans += page.items.filter { seen.insert($0.id).inserted }
            cursor = page.nextCursor
            lastUpdated = nil
        } catch {
            guard !Task.isCancelled, token == generation, filters == requestFilters else { return }
            if case let DestinationAPIError.http(status, _) = error, [401, 403, 404, 410].contains(status) {
                plans = []
                lastUpdated = nil
            }
            self.error = error.localizedDescription
        }
    }
}

struct HikingPlanDiscoveryCard: View {
    let plan: HikingPlan
    let isCached: Bool
    var showsDepartureDate = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let thumbnail = HikingPlanRouteThumbnail(lines: plan.routePreviewLines ?? []) {
                    thumbnail
                } else {
                    Image(systemName: "figure.hiking").font(.title2.weight(.medium))
                }
            }
            .foregroundStyle(HikingHomeColor.ink)
            .frame(width: 64, height: 70)
            .background(HikingHomeColor.moss, in: .rect(cornerRadius: 12))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                if !departureLabel.isEmpty {
                    Text(departureLabel).font(.caption.bold()).foregroundStyle(HikingHomeColor.ink)
                }
                Text(plan.displayTitle).font(.headline).foregroundStyle(.primary)
                if let route = plan.displayRouteTitle {
                    Text(route).font(.subheadline).foregroundStyle(.secondary)
                }
                if let region = plan.publicMeetArea, !region.isEmpty {
                    Label(region, systemImage: "mappin").font(.footnote).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { status; difficulty }
                    VStack(alignment: .leading, spacing: 4) { status; difficulty }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var departureLabel: String {
        let time = plan.startsAt.map { date in
            if showsDepartureDate { return HikingPlanTimeZone.dateLabel(date, timeZone: plan.timeZone) }
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "en_GB"),
                                                  timeZone: plan.timeZone))
        }
        return [time, plan.destinationName].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var status: some View {
        if isCached {
            Text(L10n.ui("余位待联网确认")).font(.caption).foregroundStyle(.secondary)
        } else {
            if let remaining = plan.seatsRemaining {
                let accepts = plan.joinState == "open" && remaining > 0
                let label = accepts ? L10n.ui("余 {1} 席", "\(remaining)") : (remaining == 0 ? L10n.ui("已满员") : plan.statusLabel)
                Text(label)
                    .font(.caption.bold())
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .foregroundStyle(accepts ? HikingHomeColor.ink : HikingHomeColor.muted)
                    .background(accepts ? HikingHomeColor.moss : HikingHomeColor.border, in: Capsule())
                    .accessibilityValue(plan.maxPeople.map { L10n.ui("队伍上限 {1} 人", "\($0)") } ?? "")
                if plan.lifecycle == "confirmed", (accepts || remaining == 0 || plan.visibility != "private") {
                    Text(L10n.ui("已成行")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(plan.statusLabel).font(.caption.weight(.semibold)).foregroundStyle(HikingHomeColor.ink)
            }
        }
    }

    @ViewBuilder private var difficulty: some View {
        if let difficulty = plan.difficulty.flatMap(HikingRouteDifficulty.init(rawValue:)) {
            Text(difficulty.title).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct HikingPlanRouteThumbnail: View {
    private let lines: [[CGPoint]]
    private let bounds: CGRect

    init?(lines wireLines: [[[Double]]]) {
        let valid = wireLines.compactMap { segment -> [MKMapPoint]? in
            let points = segment.compactMap(HikingGeometry.coordinate).map(MKMapPoint.init)
            return points.count == segment.count && points.count >= 2 ? points : nil
        }
        guard let origin = valid.first?.first else { return nil }
        let worldWidth = MKMapRect.world.width
        let projected = valid.map { segment in
            segment.map { point in
                var x = point.x - origin.x
                if x > worldWidth / 2 { x -= worldWidth }
                if x < -worldWidth / 2 { x += worldWidth }
                return CGPoint(x: x, y: point.y - origin.y)
            }
        }
        let extent = projected.joined().reduce(CGRect.null) { rect, point in
            rect.union(CGRect(origin: point, size: .zero))
        }
        guard max(extent.width, extent.height) > 0 else { return nil }
        lines = projected
        bounds = extent
    }

    var body: some View {
        Canvas { context, size in
            let scale = min((size.width - 20) / max(bounds.width, 0.001),
                            (size.height - 20) / max(bounds.height, 0.001))
            func fit(_ point: CGPoint) -> CGPoint {
                CGPoint(x: (point.x - bounds.midX) * scale + size.width / 2,
                        y: (point.y - bounds.midY) * scale + size.height / 2)
            }
            var trail = Path()
            for segment in lines {
                guard let start = segment.first else { continue }
                trail.move(to: fit(start))
                for point in segment.dropFirst() { trail.addLine(to: fit(point)) }
            }
            context.stroke(trail, with: .color(HikingHomeColor.ink),
                           style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            if let start = lines.first?.first {
                let position = fit(start)
                let dot = Path(ellipseIn: CGRect(x: position.x - 3, y: position.y - 3, width: 6, height: 6))
                context.fill(dot, with: .color(HikingHomeColor.surface))
                context.stroke(dot, with: .color(HikingHomeColor.ink), lineWidth: 1.5)
            }
        }
    }
}

private struct HikingPlanDateFilterSheet: View {
    let onApply: (Date?, Date?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var from: Date
    @State private var through: Date

    init(from: Date?, until: Date?, onApply: @escaping (Date?, Date?) -> Void) {
        self.onApply = onApply
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: from ?? .now)
        _from = State(initialValue: first)
        _through = State(initialValue: until.flatMap { calendar.date(byAdding: .day, value: -1, to: $0) } ??
                         calendar.date(byAdding: .day, value: 7, to: first) ?? first)
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker(L10n.ui("从"), selection: $from, displayedComponents: .date)
                DatePicker(L10n.ui("至"), selection: $through, in: from..., displayedComponents: .date)
                Button(L10n.ui("不限日期")) {
                    onApply(nil, nil)
                    dismiss()
                }
            }
            .onChange(of: from) { _, date in
                if through < date { through = date }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle(L10n.ui("出发日期"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("应用")) {
                        let calendar = Calendar.current
                        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through))
                        onApply(calendar.startOfDay(for: from), end)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
