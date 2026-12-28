import MapKit
import SwiftUI

struct HikingChatMap: View {
    let room: ChatRoom
    let sharing: ChatPublicShare
    let onMention: (String) -> Void
    let onProfile: (ChatAuthor) -> Void
    let more: AnyView
    let destinationContext: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let comments: AnyView
    let chatBar: AnyView
    let composing: Bool
    let showingChat: Bool
    @Binding var showDanmaku: Bool
    @Binding var routeDetail: HikingPublishedRoute?
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @StateObject private var layer = LiveAvatarLayer(load: HikingChatMap.avatar)

    @MainActor private static func avatar(_ person: LivePerson) async -> UIImage? {
        await AvatarImages.load(person.author.avatarUrl)
    }
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var teamList = false
    @State private var focus: String?
    @State private var pendingProfile: ChatAuthor?
    @State private var expires: Date?
    @State private var destination: HikingDestination?
    @State private var lines: [[CLLocationCoordinate2D]] = []
    @State private var distribution: ChatDistribution?
    @State private var people: [LivePerson] = []
    @State private var showPeople = true
    @State private var routesVisibility = LiveRouteVisibility.waiting
    @State private var loading = true
    @State private var refreshFailed = false
    @State private var duration = 0
    @State private var anonymous = false
    @State private var confirm = false
    @State private var notice: String?
    @State private var retry = UUID()
    @State private var now = Date()
    @State private var offset = 0.0
    @State private var generation = UUID()

    private var team: Bool { room.team != nil }
    private var recordingHere: Bool {
        recording.phase == .recording && (!team || recording.chatPlanID == room.team?.planId)
    }
    private var prefix: String { "rooms/\(room.id)/" }
    private var canShare: Bool { room.capabilities.contains(team ? "team_live" : "avatar") && room.state == "open" }

    private var visiblePeople: [LivePerson] {
        sharing.visible(peers: people, showPeers: showPeople && canShare, now: now)
    }

    private var countLabel: String {
        if !canShare { return L10n.ui("公开位置未开放") }
        if !showPeople { return visiblePeople.isEmpty ? L10n.ui("已隐藏其他头像") : L10n.ui("仅显示我的位置") }
        if loading && visiblePeople.isEmpty { return L10n.ui("正在加载公开位置…") }
        if refreshFailed && visiblePeople.isEmpty { return L10n.ui("位置刷新失败，正在重试") }
        return L10n.ui("{1} 人公开位置", "\(visiblePeople.count)") + (refreshFailed ? L10n.ui(" · 更新中") : "")
    }

    var body: some View {
        Group {
            if team {
                teamMap
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 10) {
                            comments
                            if !composing { teamLocation }
                            chatBar
                        }
                    }
            } else {
                HikingLiveDestination(layer: layer, destination: destination ?? destinationContext,
                                      routes: routes, selectRoute: selectRoute, showPeople: $showPeople,
                                      showDanmaku: $showDanmaku, people: visiblePeople,
                                      initialRouteID: destinationContext == nil && routes.count == 1 ? routes.first?.versionId : nil,
                                      areas: distribution?.areas ?? [], places: room.places ?? [], now: now,
                                      composing: composing, comments: comments, chatBar: chatBar,
                                      onProfile: onProfile, sharing: sharing, showRoutes: $routesVisibility.visible, detail: $routeDetail)
            }
        }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { mapToolbar }
            .overlay(alignment: .top) { controls }
            .sheet(isPresented: $teamList, onDismiss: {
                defer { pendingProfile = nil }
                if let pendingProfile, runtime.activeRoom?.id == room.id { onProfile(pendingProfile) }
            }) {
                ChatTeamRoster(members: room.team?.members ?? [], people: people, showing: showPeople,
                    locate: { focus = $0; teamList = false },
                    profile: { pendingProfile = $0; teamList = false })
            }
            .confirmationDialog(L10n.ui("仅向当前队员共享精确位置"), isPresented: $confirm, titleVisibility: .visible) {
                Button(L10n.ui("共享 15 分钟")) { duration = 15 }
                Button(L10n.ui("共享 1 小时")) { duration = 60 }
                Button(L10n.ui("共享 4 小时")) { duration = 240 }
                Button(L10n.ui("取消"), role: .cancel) {}
            } message: {
                Text(L10n.ui("队员可以查看你的坐标、方向和线路进度，约每分钟更新一次。离开地图或进入后台将停止共享。"))
            }
            .alert(L10n.ui("地图共享"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button(L10n.ui("知道了")) { notice = nil }
            } message: { Text(notice ?? "") }
            .onChange(of: phase) { _, value in if value == .background { clear() } }
            .onChange(of: recordingHere) { _, active in
                if !active {
                    anonymous = false
                    if team { duration = 0 }
                }
            }
            .task(id: room.id) {
                guard !team, routesVisibility == .waiting else { return }
                guard canShare, !runtime.offline else { routesVisibility = .shown; return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled, routesVisibility == .waiting { routesVisibility = .preview }
            }
            .onChange(of: room.revision) { _, _ in clear() }
            .onDisappear { if !showingChat { clear() } }
            .task(id: "\(room.id)-\(room.revision)-\(phase == .background)") {
                if phase != .background { await monitor() }
            }
            .task(id: "\(generation)-\(retry)-\(showPeople)-\(canShare)-\(phase == .background)") {
                if phase != .background && showPeople && canShare { await monitorPeople() }
            }
            .task {
                while !Task.isCancelled {
                    now = Date().addingTimeInterval(offset)
                    if people.contains(where: { $0.expiresAt <= now }) {
                        people.removeAll { $0.expiresAt <= now }
                    }
                    if let batch = distribution, (try? ChatWire.date(batch.validUntil)) ?? .distantPast <= now {
                        distribution = nil
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .task(id: duration) { if duration > 0 { await share(anonymousOnly: false) } }
            .task(id: anonymous) { if anonymous { await share(anonymousOnly: true) } }
    }

    private var teamMap: some View {
        ChatMapCanvas(layer: layer, people: visiblePeople, destination: destination, lines: lines,
                      areas: distribution?.areas ?? [], places: room.places ?? [], now: now, focus: focus)
            .overlay {
                // Keep the map interactive, including native annotation selection.
                ZStack {
                    Color.mint.opacity(0.045)
                    LinearGradient(colors: [.black.opacity(0.13), .clear, .clear, .black.opacity(0.12)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .ignoresSafeArea()
            .sheet(isPresented: Binding(get: { !layer.selection.isEmpty }, set: { if !$0 { layer.dismiss() } }),
                   onDismiss: {
                defer { pendingProfile = nil }
                if let pendingProfile, runtime.activeRoom?.id == room.id { onProfile(pendingProfile) }
            }) {
                LivePeopleSheet(layer: layer, reply: { person in
                    layer.dismiss()
                    onMention(person.name)
                }, openProfile: { person in
                    pendingProfile = person.author
                    layer.dismiss()
                })
            }
    }

    @ToolbarContentBuilder private var mapToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(team ? room.title + L10n.ui(" · 队伍") : room.title).font(.headline)
                if !team {
                    if destination?.quality == "approximate" {
                        Text(destination?.sourceKind == "osm" ? L10n.ui("近似范围 · © OpenStreetMap") : L10n.ui("近似范围 · 未核验"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(countLabel)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 4)
            .glassEffect()
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if room.capabilities.contains("team_live") || room.capabilities.contains("avatar") {
                    Toggle(team ? L10n.ui("查看队员位置") : L10n.ui("显示现场头像"), isOn: $showPeople)
                }
                if !team && recordingHere && room.capabilities.contains("presence") {
                    Toggle(L10n.ui("参与匿名人数统计（仅上传片区）"), isOn: $anonymous)
                }
                if !team, let range = distribution?.range {
                    Text(L10n.ui("匿名统计 · 近 2 分钟 ") + range + L10n.ui(" 人"))
                }

                if destination?.sourceKind == "osm",
                   let copyright = URL(string: "https://www.openstreetmap.org/copyright") {
                    Link(L10n.ui("边界数据 © OpenStreetMap contributors · ODbL"), destination: copyright)
                }
                Divider()
                more
            } label: {
                Label(L10n.ui("位置共享与更多操作"), systemImage: duration > 0 || sharing.request != nil || anonymous ? "location.fill" : "ellipsis")
            }
        }
    }

    private var teamLocation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                focus = nil
                teamList = true
            } label: {
                HStack {
                    Text(room.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(showPeople ? L10n.ui("{1} 人共享位置", "\(people.count)") : L10n.ui("{1} 人同行", "\(room.team?.members.count ?? 0)"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if canShare {
                Divider()
                Toggle(isOn: Binding(get: { duration > 0 || sharing.request != nil }, set: { enabled in
                    if enabled { confirm = true }
                    else { duration = 0; sharing.stop() }
                })) {
                    Text(L10n.ui("共享我的位置"))
                    if !recordingHere { Text(L10n.ui("开始本队徒步记录后可开启")).font(.caption) }
                }
                .disabled(!recordingHere && duration == 0 && sharing.request == nil)
                .tint(.hikingPine)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 14)
    }

    private var controls: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if !runtime.connected || refreshFailed {
                Button {
                    retry = UUID()
                    runtime.reconnectIfNeeded()
                } label: {
                    Label(L10n.ui("现场更新延迟 · 重试"), systemImage: "wifi.exclamationmark")
                        .font(.caption.bold()).padding(10)
                }.buttonStyle(.glass)
            }
            if duration > 0, let expires {
                Button(role: .destructive) { duration = 0 } label: {
                    HStack { Text(L10n.ui("立即停止")); Text(expires, style: .timer).monospacedDigit() }
                        .font(.caption.bold()).fixedSize().padding(9).background(.regularMaterial, in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: team ? .trailing : .center)
        .padding(.horizontal, 12)
        .onChange(of: showPeople) { _, value in
            if !value { people = []; layer.dismiss() }
        }
    }

    private func clear() {
        generation = UUID()
        duration = 0
        expires = nil
        anonymous = false
        people = []
        loading = true
        refreshFailed = false
        distribution = nil
        teamList = false
        pendingProfile = nil
        layer.dismiss()
    }

    private func monitor() async {
        let epoch = generation
        if let id = room.destinationId {
            let place = try? await runtime.destinationAPI.destination(id)
            guard !Task.isCancelled, epoch == generation else { return }
            destination = place
        }
        if let id = room.team?.routeVersionId {
            lines = (try? await runtime.destinationAPI.routeForFollowing(versionID: id))?.geometry?.lines ?? []
        }
        var nextBatch = Date.distantPast
        while !Task.isCancelled && generation == epoch {
            let date = Date()
            if !team, room.capabilities.contains("presence"), date >= nextBatch {
                nextBatch = date.addingTimeInterval(30)
                let batch: ChatDistribution? = try? await runtime.api.get(prefix + "presence/")
                guard !Task.isCancelled, generation == epoch else { return }
                distribution = batch
                if let batch, let end = try? ChatWire.date(batch.validUntil) {
                    nextBatch = max(date.addingTimeInterval(3), end.addingTimeInterval(-offset))
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func monitorPeople() async {
        let epoch = generation
        if let info = room.team {
            await monitorTeam(info, epoch: epoch)
            return
        }
        loading = true
        let service = LocationSharingService()
        await service.monitorAvatars(api: runtime.api, roomID: room.id) { page in
            guard generation == epoch, showPeople, canShare else { return }
            do {
                offset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
                people = try page.items.map { try LivePerson(avatar: $0) }
                routesVisibility.receive(people, now: Date().addingTimeInterval(offset))
                refreshFailed = false
            } catch { refreshFailed = true }
            loading = false
        } failed: { revoked in
            guard generation == epoch else { return }
            if revoked { people = []; layer.dismiss() }
            loading = false
            refreshFailed = true
        }
    }

    private func monitorTeam(_ info: ChatPlanInfo, epoch: UUID) async {
        let service = LocationSharingService()
        defer { service.stop() }
        loading = true
        func receive(_ page: ChatPositions) {
            guard epoch == generation, showPeople, canShare, let time = service.accept(page) else { return }
            guard page.memberRevision == info.memberRevision else {
                people = []
                refreshFailed = true
                loading = false
                return
            }
            offset = time.timeIntervalSinceNow
            do {
                people = try page.items.map { row in
                    var parts = [row.stationary == true ? L10n.ui("已停留") : L10n.ui("队员")]
                    if let progress = row.progress { parts.append(L10n.ui("线路 {1}%", "\(Int(progress * 100))")) }
                    if let heading = row.headingDeg { parts.append(L10n.ui("朝向 {1}°", "\(Int(heading))")) }
                    if let fix = recording.location, abs(fix.timestamp.timeIntervalSinceNow) < 30 {
                        let distance = fix.distance(from: CLLocation(latitude: row.point.lat, longitude: row.point.lon))
                        parts.append(L10n.ui("距你 {1} 米", "\(Int(distance))"))
                    }
                    return LivePerson(id: row.id, author: row.author, area: parts.joined(separator: " · "),
                        coordinate: .init(latitude: row.point.lat, longitude: row.point.lon),
                        avatarRevision: row.author.avatarRevision ?? row.author.avatarUrl ?? "",
                        sampledAt: try ChatWire.date(row.sampledAt), expiresAt: try ChatWire.date(row.expiresAt), look: row.look)
                }
                refreshFailed = false
            } catch { refreshFailed = true }
            loading = false
        }
        service.subscribe(api: runtime.api, roomID: room.id, receive: receive) {
            guard epoch == generation else { return }
            people = []
            refreshFailed = true
            loading = false
        }
        try? await Task.sleep(for: .seconds(5))
        while !Task.isCancelled, generation == epoch {
            if service.needsSnapshot {
                do {
                    let page: ChatPositions = try await runtime.api.get("teams/\(info.planId)/positions/")
                    guard !Task.isCancelled else { return }
                    receive(page)
                } catch {
                    guard !Task.isCancelled, epoch == generation else { return }
                    if runtime.isRevocation(error) { people = []; return }
                    refreshFailed = true
                    loading = false
                }
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func share(anonymousOnly: Bool) async {
        let epoch = generation
        let probe = ChatLocationProbe()
        let id = UUID().uuidString
        let api = runtime.api
        let path: String
        if anonymousOnly { path = "presence/sessions/" }
        else if let info = room.team { path = "teams/\(info.planId)/live/" }
        else { return }
        do {
            let session: ChatSession
            if let info = room.team, let member = info.memberRevision, let itinerary = info.itineraryRevision {
                session = try await api.post(path, body: ChatTeamStartBody(clientSessionId: id, takeover: false,
                                            policyVersion: 1, mode: "fixed", durationMinutes: duration, memberRevision: member, itineraryRevision: itinerary))
            } else if anonymousOnly, let revision = room.boundaryRevision, !team {
                guard let placeID = room.destinationId else { throw ChatMapError.unavailable }
                let place = try await runtime.destinationAPI.destination(placeID, exactBoundary: true)
                guard !Task.isCancelled, generation == epoch, place.quality == "verified",
                      place.boundaryRevision == revision, place.geometry != nil else { throw ChatMapError.unavailable }
                destination = place
                session = try await api.post(path, body: ChatAnonymousStartBody(clientSessionId: id, takeover: false,
                                policyVersion: 1, roomId: room.id, boundaryRevision: revision))
            } else { throw ChatMapError.unavailable }
            let endpoint = path + session.id + "/"
            defer { Task { let _: ChatAck? = try? await api.delete(endpoint) } }
            try Task.checkCancellation()
            if !anonymousOnly { expires = try ChatWire.date(session.leaseUntil).addingTimeInterval(-offset) }
            var sequence = 0
            var stoppedSince: CLLocation?
            while !Task.isCancelled && epoch == generation {
                let fix = try await probe.sample()
                try Task.checkCancellation()
                guard epoch == generation, phase == .active else { throw ChatMapError.changed }
                if (team || anonymousOnly) && !recordingHere { throw ChatMapError.changed }
                let stamp = fix.timestamp.ISO8601Format()
                sequence += 1
                let result: ChatAccepted
                if let member = room.team?.memberRevision {
                    if let start = stoppedSince,
                       fix.distance(from: start) > 30 || fix.horizontalAccuracy > 30 { stoppedSince = nil }
                    if stoppedSince == nil, fix.horizontalAccuracy <= 30 { stoppedSince = fix }
                    let stationary = stoppedSince.map { fix.timestamp.timeIntervalSince($0.timestamp) >= 180 }
                    let input = ChatTeamUpdateBody(generation: session.generation, seq: String(sequence), sampledAt: stamp,
                        memberRevision: member, point: .init(lon: fix.coordinate.longitude, lat: fix.coordinate.latitude),
                        accuracyM: fix.horizontalAccuracy, headingDeg: fix.course >= 0 && fix.speed > 0.8 ? fix.course : nil,
                        progress: ChatMapGeometry.progress(fix, lines: lines),
                        stationary: stationary)
                    result = try await api.put(endpoint, body: input)
                } else {
                    guard let revision = room.boundaryRevision, revision == destination?.boundaryRevision,
                          destination?.quality == "verified", let geometry = destination?.geometry,
                          ChatMapGeometry.identity(fix, geometry: geometry) == "onsite" else { throw ChatMapError.outside }
                    let input = ChatAnonymousUpdateBody(generation: session.generation, seq: String(sequence), sampledAt: stamp,
                        areaKey: ChatMapGeometry.cell(fix.coordinate, anonymous: true),
                        boundaryRevision: revision, accuracyBand: fix.horizontalAccuracy <= 50 ? "good" : "medium")
                    result = try await api.put(endpoint, body: input)
                }
                let remaining = try ChatWire.date(result.leaseUntil).timeIntervalSinceNow - offset
                if remaining <= 0 { break }
                let interval = team ? LocationSharingService.interval(session) : max(5, session.intervalSeconds)
                try await Task.sleep(for: .seconds(min(remaining, Double(interval))))
                if remaining <= Double(interval) { break }
            }
        } catch {
            if !Task.isCancelled, epoch == generation { notice = error.localizedDescription }
        }
        if !Task.isCancelled, epoch == generation {
            if anonymousOnly { anonymous = false } else { duration = 0; expires = nil }
        }
    }
}

private struct ChatTeamRoster: View {
    let members: [ChatAuthor]
    let people: [LivePerson]
    let showing: Bool
    let locate: (String) -> Void
    let profile: (ChatAuthor) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(members) { member in
                let point = people.first { $0.author.id == member.id }
                HStack {
                    Button { profile(member) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(member.name).font(.headline)
                            if let point {
                                Text(point.area).font(.subheadline)
                                Text(point.sampledAt, style: .relative).font(.caption)
                            } else {
                                Text(showing ? L10n.ui("暂无可见位置") : L10n.ui("位置图层已隐藏")).font(.subheadline)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    Spacer()
                    if let point {
                        Button(L10n.ui("看地图")) { locate(point.id) }
                    }
                }.buttonStyle(.borderless)
            }
            .navigationTitle(L10n.ui("队员 · {1} 人", "\(members.count)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.ui("完成")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
