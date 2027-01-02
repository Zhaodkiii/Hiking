import MapKit
import SwiftUI

struct TeamMapChannel: View {
    let room: ChatRoom
    let sharing: ChatPublicShare
    let onMention: (String) -> Void
    let onProfile: (ChatAuthor) -> Void
    let more: AnyView
    @Binding var showDanmaku: Bool
    let comments: AnyView
    let chatBar: AnyView
    let composing: Bool
    let showingChat: Bool
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.openOutingChat) private var openChat
    @Environment(\.scenePhase) private var phase
    @Environment(\.recordingMapPresented) private var covered
    private var suspended: Bool { covered || runtime.realtimeSuspended }
    @StateObject private var layer = LiveAvatarLayer()

    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var teamList = false
    @State private var focus: HikingMapSearchTarget?
    @State private var showRoutes = true
    @State private var pendingProfile: ChatAuthor?
    @State private var expires: Date?
    @State private var destination: HikingDestination?
    @State private var route: HikingPublishedRoute?
    @State private var routeFailed = false
    private var lines: [[CLLocationCoordinate2D]] { route?.geometry?.lines ?? [] }
    @State private var people: [LivePerson] = []
    @State private var showPeople = true
    @State private var refreshFailed = false
    @State private var duration = 0
    @State private var localSession: String?
    @State private var confirm = false
    @Environment(\.appFeedback) private var feedback
    @State private var retry = UUID()
    @State private var now = Date()
    @State private var offset = 0.0
    @State private var generation = UUID()

    private var recordingHere: Bool {
        recording.phase == .recording && recording.chatPlanID == room.team?.planId
    }
    private var canShare: Bool { room.capabilities.contains("team_live") && room.state == "open" }

    private var visiblePeople: [LivePerson] {
        sharing.visible(peers: people, showPeers: showPeople && canShare, now: now)
    }

    var body: some View {
        teamMap
            .overlay(alignment: .bottom) {
                if !layer.selection.isEmpty {
                    HikingLivePeoplePanel(layer: layer, live: recording.liveInteraction,
                                          profile: { person in layer.dismiss(); onProfile(person.author) },
                                          onDirect: { openChat?($0, $1) }, reply: { person in
                        layer.dismiss()
                        onMention(person.name)
                    })
                } else {
                    bottomControls
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { mapToolbar }
            .overlay(alignment: .top) { controls.padding(.trailing, 58) }
            .sheet(isPresented: $teamList, onDismiss: {
                defer { pendingProfile = nil }
                if let pendingProfile, runtime.activeRoom?.id == room.id { onProfile(pendingProfile) }
            }) {
                ChatTeamRoster(members: room.team?.members ?? [], people: people, showing: showPeople,
                    locate: { id in
                        if let point = people.first(where: { $0.id == id && $0.expiresAt > now }) {
                            focus = .init(name: point.name, coordinate: point.coordinate)
                        }
                        teamList = false
                    },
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
            .onChange(of: phase) {
                if phase == .background {
                    duration = 0
                    expires = nil
                    sharing.stop()
                }
            }
            .onChange(of: suspended) { if suspended { clear(); sharing.stop() } }
            .onChange(of: recordingHere) { _, active in
                if !active { duration = 0 }
            }
            .onChange(of: room.revision) { _, _ in clear() }
            .onDisappear { if !showingChat { clear() } }
            .task(id: "\(room.id)-\(room.revision)-\(room.team?.routeVersionId ?? "")-\(retry)-\(suspended)") {
                if !suspended { await monitor() }
            }
            .task(id: "\(generation)-\(retry)-\(showPeople)-\(canShare)-\(suspended)") {
                if !suspended && showPeople && canShare { await monitorPeople() }
            }
            .task(id: suspended) {
                guard !suspended else { return }
                while !Task.isCancelled {
                    now = Date().addingTimeInterval(offset)
                    if people.contains(where: { $0.expiresAt <= now }) {
                        people.removeAll { $0.expiresAt <= now }
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .task(id: duration) { if duration > 0 { await share() } }
    }

    private var bottomControls: some View {
        VStack(spacing: 10) {
            if !composing {
                if let team = room.team, room.state == "open" {
                    LiveMapRecordingButton(route: showRoutes ? route : nil,
                                           channel: .team(team.planId), commentsEnabled: showDanmaku)
                        .id(team.routeVersionId)
                        .disabled(!recording.canResume && showRoutes && team.routeVersionId != nil && route == nil)
                }
                teamLocation
            }
            chatBar
        }
    }

    private var teamMap: some View {
        HikingLiveMapCanvas(layer: layer, people: visiblePeople, destination: destination,
                            routes: route.map { [$0] } ?? [], places: room.places ?? [], now: now,
                            selectedID: .constant(route?.versionId), showRoutes: $showRoutes,
                            showPeople: $showPeople, showDanmaku: $showDanmaku, onProfile: onProfile,
                            hasRoom: true, home: .channel(room.id), comments: comments,
                            focusTarget: focus, teamChannel: true)
    }

    @ToolbarContentBuilder private var mapToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(room.title + L10n.ui(" · 队伍")).font(.headline)
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 4)
            .glassEffect()
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if room.capabilities.contains("team_live") {
                    Toggle(L10n.ui("查看队员位置"), isOn: $showPeople)
                }
                if destination?.sourceKind == "osm",
                   let copyright = URL(string: "https://www.openstreetmap.org/copyright") {
                    Link(L10n.ui("边界数据 © OpenStreetMap contributors · ODbL"), destination: copyright)
                }
                Divider()
                more
            } label: {
                Label(L10n.ui("位置共享与更多操作"), systemImage: duration > 0 || sharing.request != nil ? "location.fill" : "ellipsis")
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
            if showRoutes && routeFailed {
                Button(L10n.ui("重新加载")) { retry = UUID() }.buttonStyle(.glass)
            }
            if runtime.connectionDelayed || runtime.offline || refreshFailed {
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
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 12)
        .onChange(of: showPeople) { _, value in
            if !value { people = []; layer.dismiss() }
        }
    }

    private func clear() {
        generation = UUID()
        duration = 0
        expires = nil
        people = []
        refreshFailed = false
        teamList = false
        pendingProfile = nil
        layer.dismiss()
    }

    private func monitor() async {
        let epoch = generation
        routeFailed = false
        if route?.versionId != room.team?.routeVersionId { route = nil }
        if let id = room.destinationId {
            let place = try? await runtime.destinationAPI.destination(id)
            guard !Task.isCancelled, epoch == generation else { return }
            destination = place
        }
        if let id = room.team?.routeVersionId, route == nil {
            let result: HikingPublishedRoute?
            if let info = room.team, info.teamOnly == true {
                result = try? await runtime.api.teamRoute(id, planID: info.planId)
            } else {
                result = try? await TrailTeamSession.verifiedRoute(id, api: runtime.destinationAPI)
            }
            guard !Task.isCancelled, epoch == generation else { return }
            route = result
            routeFailed = result == nil
        }
    }

    private func monitorPeople() async {
        guard let info = room.team else { return }
        await monitorTeam(info, epoch: generation)
    }

    private func monitorTeam(_ info: ChatPlanInfo, epoch: UUID) async {
        let service = LocationSharingService()
        defer { service.stop() }
        func receive(_ page: ChatPositions) {
            guard epoch == generation, showPeople, canShare, let time = service.accept(page) else { return }
            guard page.memberRevision == info.memberRevision else {
                people = []
                refreshFailed = true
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
                        sampledAt: try ChatWire.date(row.sampledAt), expiresAt: try ChatWire.date(row.expiresAt),
                        sourceRoomID: room.id, isMine: row.id == localSession || row.id == recording.liveInteraction.team.sessionID?.uuidString.lowercased(),
                        look: row.look, teamOnly: true)
                }
                refreshFailed = false
            } catch { refreshFailed = true }
        }
        service.subscribe(api: runtime.api, roomID: room.id, receive: receive) {
            guard epoch == generation else { return }
            people = []
            refreshFailed = true
        }
        try? await Task.sleep(for: .seconds(5))
        while !Task.isCancelled, generation == epoch {
            if !runtime.api.availability.backgrounded && service.needsSnapshot {
                do {
                    let page: ChatPositions = try await runtime.api.get("teams/\(info.planId)/positions/")
                    guard !Task.isCancelled else { return }
                    receive(page)
                } catch {
                    guard !Task.isCancelled, epoch == generation else { return }
                    if runtime.isRevocation(error) { people = []; return }
                    refreshFailed = true
                }
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func share() async {
        let epoch = generation
        let probe = ChatLocationProbe()
        let id = UUID().uuidString
        let api = runtime.api
        do {
            guard let info = room.team, let member = info.memberRevision, let itinerary = info.itineraryRevision else {
                throw ChatMapError.unavailable
            }
            let path = "teams/\(info.planId)/live/"
            let session: ChatSession = try await api.post(path, body: ChatTeamStartBody(clientSessionId: id, takeover: false,
                policyVersion: 1, mode: "fixed", durationMinutes: duration, memberRevision: member, itineraryRevision: itinerary))
            let endpoint = path + session.id + "/"
            localSession = session.id
            defer {
                if localSession == session.id { localSession = nil }
                Task { let _: ChatAck? = try? await api.delete(endpoint) }
            }
            try Task.checkCancellation()
            expires = try ChatWire.date(session.leaseUntil).addingTimeInterval(-offset)
            var sequence = 0
            var stoppedSince: CLLocation?
            while !Task.isCancelled && epoch == generation {
                let fix = try await probe.sample()
                try Task.checkCancellation()
                guard epoch == generation, phase == .active, recordingHere else { throw ChatMapError.changed }
                sequence += 1
                if let start = stoppedSince,
                   fix.distance(from: start) > 30 || fix.horizontalAccuracy > 30 { stoppedSince = nil }
                if stoppedSince == nil, fix.horizontalAccuracy <= 30 { stoppedSince = fix }
                let stationary = stoppedSince.map { fix.timestamp.timeIntervalSince($0.timestamp) >= 180 }
                let input = ChatTeamUpdateBody(generation: session.generation, seq: String(sequence), sampledAt: fix.timestamp.ISO8601Format(),
                    memberRevision: member, point: .init(lon: fix.coordinate.longitude, lat: fix.coordinate.latitude),
                    accuracyM: fix.horizontalAccuracy, headingDeg: fix.course >= 0 && fix.speed > 0.8 ? fix.course : nil,
                    progress: ChatMapGeometry.progress(fix, lines: lines), stationary: stationary)
                let result: ChatAccepted = try await api.put(endpoint, body: input)
                let remaining = try ChatWire.date(result.leaseUntil).timeIntervalSinceNow - offset
                if remaining <= 0 { break }
                let interval = LocationSharingService.interval(session)
                try await Task.sleep(for: .seconds(min(remaining, Double(interval))))
                if remaining <= Double(interval) { break }
            }
        } catch {
            if !Task.isCancelled, epoch == generation { feedback.error(error.localizedDescription, source: "chat.map") }
        }
        if !Task.isCancelled, epoch == generation { duration = 0; expires = nil }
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
