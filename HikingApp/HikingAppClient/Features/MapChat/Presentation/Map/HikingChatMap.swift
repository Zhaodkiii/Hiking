import MapKit
import SwiftUI

struct HikingChatMap: View {
    let room: ChatRoom
    let onMention: (String) -> Void
    let onProfile: (ChatAuthor) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @StateObject private var layer = LiveAvatarLayer(load: HikingChatMap.avatar)

    @MainActor private static func avatar(_ person: LivePerson) async -> UIImage? {
        guard let raw = person.author.avatarUrl, let url = URL(string: raw), url.scheme == "https",
              let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: url),
              response.url?.scheme == "https", data.count <= 2_000_000 else { return nil }
        return UIImage(data: data)?.preparingThumbnail(of: .init(width: 96, height: 96))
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
    @State private var showPeople = false
    @State private var duration = 0
    @State private var anonymous = false
    @State private var confirm = false
    @State private var notice: String?
    @State private var dirty = true
    @State private var now = Date()
    @State private var offset = 0.0
    @State private var generation = UUID()

    private var team: Bool { room.team != nil }
    private var recordingHere: Bool {
        recording.phase == .recording && (!team || recording.chatPlanID == room.team?.planId)
    }
    private var prefix: String { "rooms/\(room.id)/" }
    private var canShare: Bool { room.capabilities.contains(team ? "team_live" : "avatar") && room.state == "open" }

    var body: some View {
        ChatMapCanvas(layer: layer, people: people, destination: destination, lines: lines,
                      areas: distribution?.areas ?? [], places: room.places ?? [], now: now, focus: focus)
            .overlay(alignment: .topTrailing) { controls.padding(12) }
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
            .sheet(isPresented: $teamList, onDismiss: {
                defer { pendingProfile = nil }
                if let pendingProfile, runtime.activeRoom?.id == room.id { onProfile(pendingProfile) }
            }) {
                ChatTeamRoster(members: room.team?.members ?? [], people: people, showing: showPeople,
                    locate: { focus = $0; teamList = false },
                    profile: { pendingProfile = $0; teamList = false })
            }
            .confirmationDialog(team ? "仅向当前队员共享精确位置" : "在地点聊天室公开头像和大致位置",
                                isPresented: $confirm, titleVisibility: .visible) {
                if team {
                    Button("向队员共享") { duration = 1 }
                } else {
                    ForEach([15, 30, 60], id: \.self) { minutes in
                        Button("公开 \(minutes) 分钟") { duration = minutes }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(team ? "队员可以查看你的实时坐标、方向和线路进度。离开地图或进入后台将停止共享。" :
                        "包括场外用户在内的聊天室成员可查看你的头像和约 200 至 300 米的片区。离开地图或进入后台将停止共享。")
            }
            .alert("地图共享", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("知道了") { notice = nil }
            } message: { Text(notice ?? "") }
            .onChange(of: runtime.updateRevision) { dirty = true }
            .onChange(of: phase) { _, value in if value == .background { clear() } }
            .onChange(of: recordingHere) { _, active in
                if !active {
                    anonymous = false
                    if team { duration = 0 }
                }
            }
            .onChange(of: room.revision) { _, _ in clear() }
            .onDisappear { clear() }
            .task(id: "\(room.id)-\(room.revision)-\(phase == .background)") {
                if phase != .background { await monitor() }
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

    private var controls: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let info = room.team {
                Button {
                    focus = nil
                    teamList = true
                } label: {
                    Label(showPeople ? "\(info.members.count) 人 · \(people.count) 人共享" : "队员 \(info.members.count) 人",
                          systemImage: "person.3.fill")
                        .font(.caption.bold()).padding(9).background(.regularMaterial, in: Capsule())
                }
            }
            if showPeople && !team {
                Text(people.isEmpty ? "暂无公开头像" : "\(people.count) 人公开位置")
                    .font(.caption.bold()).padding(9).background(.regularMaterial, in: Capsule())
            }
            if duration > 0, let expires {
                Button(role: .destructive) { duration = 0 } label: {
                    HStack { Text("立即停止"); Text(expires, style: .timer).monospacedDigit() }
                        .font(.caption.bold()).fixedSize().padding(9).background(.regularMaterial, in: Capsule())
                }
            }
            if let range = distribution?.range {
                Label("匿名参与 \(range) 人", systemImage: "person.2").font(.caption.bold())
                    .padding(9).background(.regularMaterial, in: Capsule())
            }
            Menu {
                if room.capabilities.contains("team_live") || room.capabilities.contains("avatar") {
                    Toggle(team ? "查看队员位置" : "显示现场头像", isOn: $showPeople)
                }
                if canShare {
                    if duration > 0 {
                        Button("停止共享位置", role: .destructive) { duration = 0 }
                    } else {
                        Button(team && !recordingHere ? "开始本队徒步记录后可共享" :
                            team ? "向队员共享位置" : "公开我的大致位置") { confirm = true }
                            .disabled(team && !recordingHere)
                    }
                }
                if !team && room.capabilities.contains("presence") {
                    Toggle(recordingHere ? "参与匿名人数统计（仅上传片区）" : "徒步记录中可参与匿名统计", isOn: $anonymous)
                        .disabled(!recordingHere)
                }
                if !team && distribution?.status == "insufficient" {
                    Text("参与人数较少，暂不展示统计")
                }
            } label: {
                Label(duration > 0 ? "位置共享中" : anonymous ? "匿名统计中" : "地图图层",
                      systemImage: duration > 0 ? "location.fill" : "square.3.layers.3d")
                    .font(.subheadline.bold()).padding(11)
                    .background(.regularMaterial, in: Capsule())
            }
            .onChange(of: showPeople) { _, value in
                if !value { people = []; layer.dismiss() }
                dirty = true
            }
        }
    }

    private func clear() {
        generation = UUID()
        duration = 0
        expires = nil
        anonymous = false
        people = []
        distribution = nil
        teamList = false
        pendingProfile = nil
        layer.dismiss()
    }

    private func monitor() async {
        let epoch = generation
        if let id = room.destinationId { destination = try? await runtime.destinationAPI.destination(id) }
        if let id = room.team?.routeVersionId {
            lines = (try? await runtime.destinationAPI.routeVersion(id))?.geometry?.lines ?? []
        }
        if team { showPeople = room.capabilities.contains("team_live") }
        var next = Date.distantPast, nextBatch = Date.distantPast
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
            if showPeople, dirty || date >= next {
                dirty = false
                next = date.addingTimeInterval(team ? 10 : 20)
                do {
                    let snapshot = try await loadPeople()
                    guard !Task.isCancelled, generation == epoch else { return }
                    if showPeople { people = snapshot }
                } catch {
                    people = []
                    if case ChatMapError.changed = error { clear(); notice = error.localizedDescription; return }
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func loadPeople() async throws -> [LivePerson] {
        func person(_ id: String, _ author: ChatAuthor, _ area: String, _ p: ChatPoint,
                    _ sampled: String, _ expires: String) throws -> LivePerson {
            LivePerson(id: id, author: author, area: area, coordinate: .init(latitude: p.lat, longitude: p.lon),
                       avatarRevision: author.avatarUrl ?? "", sampledAt: try ChatWire.date(sampled),
                       expiresAt: try ChatWire.date(expires))
        }
        if let info = room.team {
            let page: ChatPositions = try await runtime.api.get("teams/\(info.planId)/positions/")
            guard page.memberRevision == info.memberRevision else { throw ChatMapError.changed }
            offset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
            return try page.items.map { row in
                var parts = [row.stationary == true ? "已停留" : "队员"]
                if let progress = row.progress { parts.append("线路 \(Int(progress * 100))%") }
                if let heading = row.headingDeg { parts.append("朝向 \(Int(heading))°") }
                if let fix = recording.location, abs(fix.timestamp.timeIntervalSinceNow) < 30 {
                    let distance = fix.distance(from: CLLocation(latitude: row.point.lat, longitude: row.point.lon))
                    parts.append("距你 \(Int(distance)) 米")
                }
                return try person(row.id, row.author, parts.joined(separator: " · "), row.point, row.sampledAt, row.expiresAt)
            }
        }
        let page: ChatAvatars = try await runtime.api.get(prefix + "avatar-shares/")
        offset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
        return try page.items.map { try person($0.id, $0.author, $0.label, $0.center, $0.sampledAt, $0.expiresAt) }
    }

    private func share(anonymousOnly: Bool) async {
        let epoch = generation
        let probe = ChatLocationProbe()
        let id = UUID().uuidString
        let api = runtime.api
        let path = anonymousOnly ? "presence/sessions/" :
            room.team.map { "teams/\($0.planId)/live/" } ?? prefix + "avatar-shares/"
        do {
            let session: ChatSession
            if let info = room.team, let member = info.memberRevision, let itinerary = info.itineraryRevision {
                session = try await api.post(path, body: ChatTeamStartBody(clientSessionId: id, takeover: false,
                                            policyVersion: 1, memberRevision: member, itineraryRevision: itinerary))
            } else if let revision = room.boundaryRevision, !team {
                if anonymousOnly {
                    session = try await api.post(path, body: ChatAnonymousStartBody(clientSessionId: id, takeover: false,
                                    policyVersion: 1, roomId: room.id, boundaryRevision: revision))
                } else {
                    session = try await api.post(path, body: ChatAvatarStartBody(clientSessionId: id, takeover: false,
                                    policyVersion: 1, boundaryRevision: revision, durationMinutes: duration))
                }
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
                    let input = ChatAvatarUpdateBody(generation: session.generation, seq: String(sequence), sampledAt: stamp,
                        areaKey: ChatMapGeometry.cell(fix.coordinate, anonymous: anonymousOnly),
                        boundaryRevision: revision, accuracyBand: fix.horizontalAccuracy <= 50 ? "good" : "medium")
                    result = try await api.put(endpoint, body: input)
                }
                let remaining = try ChatWire.date(result.leaseUntil).timeIntervalSinceNow - offset
                if remaining <= 0 { break }
                try await Task.sleep(for: .seconds(min(remaining, Double(max(5, session.intervalSeconds)))))
                if remaining <= Double(session.intervalSeconds) { break }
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
                                Text(showing ? "暂无可见位置" : "位置图层已隐藏").font(.subheadline)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    Spacer()
                    if let point {
                        Button("看地图") { locate(point.id) }
                    }
                }.buttonStyle(.borderless)
            }
            .navigationTitle("队员 · \(members.count) 人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
