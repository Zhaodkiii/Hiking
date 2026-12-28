import MapKit
import SwiftUI

struct HikingPlanBriefingView: View {
    let api: DestinationAPI
    let planID: String
    let title: String
    let route: HikingPublishedRoute?
    let startAllowed: Bool
    var expectedItineraryRevision: Int?
    let onStart: (String, String?, HikingPublishedRoute?) -> Void

    @Environment(\.scenePhase) private var scene
    @ObservedObject private var offlineRoutes = HikingOfflineRouteStore.shared
    @State private var entry: HikingPlanBriefingCache.Entry?
    @State private var loadedRoute: HikingPublishedRoute?
    @State private var fromCache = false
    @State private var loading = true
    @State private var starting = false
    @State private var error: String?
    @State private var actionError: String?
    @State private var showsStartWithoutMap = false

    private var cache: HikingPlanBriefingCache? {
        api.accountID.map { HikingPlanBriefingCache(server: api.baseURL, accountID: $0) }
    }

    var body: some View {
        List {
            if let entry {
                briefing(entry)
            } else if loading {
                ProgressView(L10n.ui("加载行前卡"))
            } else {
                ContentUnavailableView {
                    Label(L10n.ui("行前卡暂时不可读"), systemImage: "lock")
                } description: {
                    Text(error ?? L10n.ui("行前卡开放给发起人和符合条件的成员。"))
                } actions: {
                    Button(L10n.ui("重新加载")) { Task { await load() } }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let entry, entry.startAllowed {
                Button {
                    Task { await begin(entry) }
                } label: {
                    Label(starting ? L10n.ui("正在准备线路…") : L10n.ui("开始个人徒步记录"), systemImage: "figure.hiking")
                        .frame(maxWidth: 460, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(HikingHomeColor.pine)
                .foregroundStyle(HikingHomeColor.cream)
                .buttonBorderShape(.capsule)
                .disabled(starting)
                .padding(.vertical, 8)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .accessibilityIdentifier("hiking.plan.localStart")
            }
        }
        .scrollContentBackground(.hidden)
        .background(HikingHomeColor.paper)
        .tint(HikingHomeColor.ink)
        .navigationTitle(L10n.ui("行前卡"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: RefreshContext(accountID: api.accountID, active: scene == .active)) {
            if scene == .active { await load() }
        }
        .refreshable { await load() }
        .confirmationDialog(L10n.ui("暂时无法读取参考线路"), isPresented: $showsStartWithoutMap, titleVisibility: .visible) {
            if let entry {
                Button(L10n.ui("开始记录自己的轨迹")) { onStart(planID, entry.briefing.routeVersionId, nil) }
            }
            Button(L10n.ui("稍后"), role: .cancel) {}
        } message: {
            Text(L10n.ui("仍可录制自己的轨迹，开始后不会显示参考线路。"))
        }
    }

    @ViewBuilder private func briefing(_ record: HikingPlanBriefingCache.Entry) -> some View {
        let snapshot = record.briefing
        Section {
            HikingPlanTripHeading(icon: "map", eyebrow: snapshot.destinationName ?? L10n.ui("行前卡"),
                                  title: record.title, detail: L10n.ui("第 {1} 版", "\(snapshot.itineraryRevision)"))
        }
        Section(L10n.ui("集合与出发")) {
            if fromCache {
                Label(L10n.ui("离线行前卡"), systemImage: "wifi.slash").font(.headline)
                Text(L10n.ui("更新于 ") + record.savedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                Text(L10n.ui("联网后可刷新确认安排。")).foregroundStyle(.secondary)
            }
            if let change = snapshot.changeReason, !change.isEmpty {
                Label(change, systemImage: "arrow.triangle.2.circlepath")
            }
            LabeledContent(L10n.ui("集合时间"), value: format(snapshot.meetAt, zone: snapshot.timezone))
            LabeledContent(L10n.ui("出发时间"), value: format(snapshot.startsAt, zone: snapshot.timezone))
            if let zone = snapshot.timezone { LabeledContent(L10n.ui("行程时区"), value: zone) }
        }
        comparisons(snapshot)
        meeting(snapshot.meeting)
        if snapshot.routeAvailable {
            Section(L10n.ui("固定线路")) {
                if let thumbnail = HikingPlanRouteThumbnail(lines: snapshot.routePreviewLines ?? []) {
                    thumbnail.frame(height: 135)
                        .background(HikingHomeColor.moss, in: .rect(cornerRadius: 14))
                        .accessibilityLabel(L10n.ui("线路轨迹预览"))
                }
                if let package = package(for: snapshot) {
                    NavigationLink {
                        HikingOfflineRouteView(api: api, package: package, selectRoute: nil)
                    } label: {
                        Label(L10n.ui("离线线路 · 第 {1} 版", "\(package.route.versionNo)"), systemImage: "checkmark.circle")
                    }
                } else if !fromCache, let route = loadedRoute ?? route, sameVersion(route, snapshot.routeVersionId) {
                    NavigationLink {
                        HikingPublishedRouteView(api: api, initial: route, selectRoute: nil)
                    } label: {
                        Label(L10n.ui("查看线路和下载"), systemImage: "map")
                    }
                } else {
                    Label(L10n.ui("这个线路版本尚未下载"), systemImage: "arrow.down.circle")
                }
                if let routeTitle = snapshot.routeTitle { Text(routeTitle).foregroundStyle(.secondary) }
            }
        }
        if let notes = snapshot.announcements, !notes.isEmpty {
            Section(L10n.ui("队内公告")) {
                ForEach(notes) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.body)
                        Text(format(item.createdAt, zone: snapshot.timezone))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        let preparation = [
            (L10n.ui("装备"), snapshot.equipment),
            (L10n.ui("要求"), snapshot.requirements),
            (L10n.ui("交通安排"), snapshot.transportNote),
        ].compactMap { title, text in text.flatMap { $0.isEmpty ? nil : (title, $0) } }
        if !preparation.isEmpty {
            Section(L10n.ui("行前准备")) {
                ForEach(preparation, id: \.0) { label, text in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label).font(.headline)
                        Text(text).foregroundStyle(.secondary)
                    }
                }
            }
        }
        if let actionError {
            Section { Text(actionError).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func comparisons(_ snapshot: HikingPlanMemberBriefing) -> some View {
        let changes: [(String, HikingPlanMemberBriefing.Change<String>?)] = [
            (L10n.ui("集合时间"), snapshot.publicDiff?.meetAt),
            (L10n.ui("出发时间"), snapshot.publicDiff?.startsAt),
            (L10n.ui("预计结束"), snapshot.publicDiff?.endsEta),
        ]
        let dateChanges = changes.compactMap { label, change in change.map { (label, $0) } }
        if !dateChanges.isEmpty || snapshot.restrictedDiff?.meeting != nil || snapshot.publicDiff?.routeVersionId != nil {
            Section(L10n.ui("行程变更")) {
                ForEach(dateChanges, id: \.0) { label, change in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(label).font(.headline)
                        Text(L10n.ui("原安排 ") + format(change.from, zone: snapshot.timezone)).foregroundStyle(.secondary)
                        Text(L10n.ui("新安排 ") + format(change.to, zone: snapshot.timezone))
                    }
                }
                if let change = snapshot.restrictedDiff?.meeting {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.ui("集合点已变更")).font(.headline)
                        Text(L10n.ui("原地址 ") + (change.from?.address ?? L10n.ui("未填写"))).foregroundStyle(.secondary)
                        Text(L10n.ui("新地址 ") + (change.to?.address ?? L10n.ui("查阅下方地图")))
                    }
                }
                if snapshot.publicDiff?.routeVersionId != nil {
                    Text(L10n.ui("线路已更换，可查看下方固定版本。"))
                }
            }
        }
    }

    private func canStart(_ snapshot: HikingPlanMemberBriefing) async -> Bool {
        guard snapshot.routeAvailable || !snapshot.hasRoute else { return false }
        if let expected = expectedItineraryRevision {
            return startAllowed && expected == snapshot.itineraryRevision
                && snapshot.lifecycle.map { $0 == "confirmed" || $0 == "scheduled" } != false
        }
        guard let current = try? await api.plan(planID), current.itineraryRevision == snapshot.itineraryRevision else {
            return false
        }
        return current.canStartPersonalRecording
    }

    private func meeting(_ meeting: HikingPlanMeeting?) -> some View {
        Section(L10n.ui("成员集合点")) {
            if let meeting {
                if let address = meeting.address, !address.isEmpty {
                    Label(address, systemImage: "mappin.and.ellipse").font(.headline)
                }
                if let instructions = meeting.instructions, !instructions.isEmpty { Text(instructions) }
                if let emergency = meeting.emergencyGuidance, !emergency.isEmpty {
                    Label(emergency, systemImage: "phone")
                }
                if let lon = meeting.lon, let lat = meeting.lat, let coordinate = HikingGeometry.coordinate([lon, lat]) {
                    Map(initialPosition: .region(.init(center: HikingCoordinates.mapPoint(coordinate), latitudinalMeters: 1000, longitudinalMeters: 1000)),
                        interactionModes: [.pan, .zoom]) {
                        Marker(L10n.ui("集合点"), coordinate: HikingCoordinates.mapPoint(coordinate))
                    }
                    .mapStyle(.standard(elevation: .realistic))
                    .frame(height: 200)
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityLabel(L10n.ui("集合点地图"))
                    Button(L10n.ui("在地图中查看集合点"), systemImage: "arrow.triangle.turn.up.right.diamond") {
                        let place = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
                        place.name = meeting.address ?? L10n.ui("集合点")
                        place.openInMaps()
                    }
                }
            } else {
                Text(L10n.ui("发起人尚未设置精确集合点。")).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        loading = true
        entry = nil
        loadedRoute = nil
        fromCache = false
        error = nil
        actionError = nil
        defer { loading = false }
        guard let cache else {
            error = L10n.ui("登录后可查看本人有权限的行前卡。")
            return
        }
        do {
            let snapshot = try await api.planBriefing(planID)
            try Task.checkCancellation()
            let start = await canStart(snapshot)
            try Task.checkCancellation()
            let fresh = HikingPlanBriefingCache.Entry(title: title, savedAt: .now, startAllowed: start, briefing: snapshot)
            do {
                try cache.save(snapshot, title: title, startAllowed: start, now: fresh.savedAt)
            } catch {
                actionError = L10n.ui("无法将行前卡保存到此设备。")
            }
            entry = fresh
            if snapshot.routeAvailable, let versionID = snapshot.routeVersionId,
               route.map({ sameVersion($0, versionID) }) != true {
                let preview = await api.routePreview(versionID: versionID)
                guard !Task.isCancelled, entry?.briefing.routeVersionId == versionID else { return }
                loadedRoute = preview
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if HikingPlanMemberLabels.canUseOfflineAfter(error) {
                entry = cache.load(planID)
                fromCache = entry != nil
            } else if case let DestinationAPIError.http(status, _) = error, [401, 403, 404].contains(status) {
                cache.remove(planID)
            } else if case DestinationAPIError.signIn = error {
                cache.remove(planID)
            }
            self.error = HikingPlanMemberLabels.message(error)
        }
    }

    private func begin(_ record: HikingPlanBriefingCache.Entry) async {
        guard !starting else { return }
        starting = true
        actionError = nil
        defer { starting = false }
        let snapshot = record.briefing
        guard snapshot.hasRoute else {
            onStart(planID, nil, nil)
            return
        }
        guard snapshot.routeAvailable, let versionID = snapshot.routeVersionId, let routeID = snapshot.routeId else {
            actionError = L10n.ui("参考线路已无法访问。请检查最新的行前安排。")
            return
        }
        do {
            let resolved = try await api.routeForFollowing(versionID: versionID)
            try Task.checkCancellation()
            guard entry?.briefing.itineraryRevision == snapshot.itineraryRevision,
                  entry?.briefing.routeVersionId == versionID,
                  routeID.lowercased() == resolved.id.lowercased() else {
                actionError = L10n.ui("行程线路已变更，请重新确认。")
                return
            }
            onStart(planID, versionID, resolved)
        } catch is CancellationError {
            return
        } catch DestinationAPIError.http(let status, _) where [401, 403, 404, 410].contains(status) {
            await load()
            actionError = L10n.ui("参考线路已无法访问。请检查最新的行前安排。")
        } catch {
            guard !Task.isCancelled else { return }
            showsStartWithoutMap = true
        }
    }

    private func package(for snapshot: HikingPlanMemberBriefing) -> HikingDownloadedRoute? {
        offlineRoutes.packages(server: api.baseURL).first { sameVersion($0.route, snapshot.routeVersionId) }
    }

    private func sameVersion(_ route: HikingPublishedRoute, _ expected: String?) -> Bool {
        guard let expected else { return false }
        return route.versionId.caseInsensitiveCompare(expected) == .orderedSame
    }

    private struct RefreshContext: Equatable {
        let accountID: Int64?
        let active: Bool
    }

    private func format(_ timestamp: String?, zone: String?) -> String {
        HikingPlanMemberLabels.schedule(HikingPlanMemberLabels.date(timestamp), in: zone)
    }
}
