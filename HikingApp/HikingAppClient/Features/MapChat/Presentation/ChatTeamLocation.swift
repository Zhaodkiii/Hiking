import CoreLocation
import MapKit
import SwiftUI

/// A foreground-only session. Coordinates never enter the chat outbox or the attachment draft.
struct ChatTeamLocationView: View {
    let room: ChatRoom
    let onSend: () -> Void
    var embedded = false
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var picking = false
    @State private var duration = 0
    @State private var points = [ChatTeamPoint]()
    @State private var confirm = false
    @State private var ends: Date?
    @State private var problem: String?
    @State private var stopped = false
    @State private var takeoverMinutes = 0
    @State private var takeover = false
    @State private var sending = false
    @State private var lastUpdate: Date?
    @State private var staleMap = false
    @State private var stoppingEndpoint = ""
    @State private var stoppedSessions = Set<String>()
    @State private var pin: CLLocationCoordinate2D?
    @State private var label = ""
    @State private var retry = 0
    @State private var denied = false
    @State private var activeLease: String?

    private var authorized: Bool {
        guard let live = runtime.activeRoom, live.id == room.id, live.type == "team", live.chatAllowsSend,
              live.visibilityRevision == room.visibilityRevision, let team = room.team else { return false }
        return live.team?.membershipEpoch == team.membershipEpoch &&
               live.team?.memberRevision == team.memberRevision &&
               live.team?.itineraryRevision == team.itineraryRevision
    }

    var body: some View {
        VStack(spacing: 0) {
            teamMap.frame(minHeight: 80)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary).font(.footnote).padding(.horizontal)
                    }
                    if denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link(L10n.ui("打开定位设置"), destination: settings).padding(.horizontal)
                    }
                    actions
                }.padding(.vertical, 8)
            }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: picking || problem != nil ? 170 : 144)
        }
        .confirmationDialog(L10n.ui("与当前队员共享精确位置，最晚到行程结束"), isPresented: $confirm, titleVisibility: .visible) {
            Button(L10n.ui("15 分钟")) { duration = 15 }
            Button(L10n.ui("1 小时")) { duration = 60 }
            Button(L10n.ui("4 小时")) { duration = 240 }
        }
        .confirmationDialog(L10n.ui("另一台设备正在共享，是否在此设备接管？"), isPresented: Binding(
            get: { takeoverMinutes > 0 }, set: { if !$0 { takeoverMinutes = 0 } }
        ), titleVisibility: .visible, presenting: takeoverMinutes > 0 ? takeoverMinutes : nil) { minutes in
            Button(L10n.ui("接管位置共享")) { takeover = true; duration = minutes }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .onChange(of: phase) { _, value in
            if value == .background { stopAndClear() }
            if value == .active { updatePermission() }
        }
        .onChange(of: authorized) { _, allowed in if !allowed { stopAndClear() } }
        .onDisappear { stopAndClear() }
        .task(id: duration) { if duration > 0 { await share(duration) } }
        .task(id: "\(phase == .background)-\(retry)-\(authorized)") {
            guard authorized, let team = room.team, phase != .background, runtime.activeRoom?.capabilities.contains("team_live") == true else { return }
            let service = LocationSharingService()
            let epoch = runtime.generation
            defer { service.stop() }
            @MainActor func clear() {
                points = []; lastUpdate = nil; staleMap = true; duration = 0
            }
            @MainActor func receive(_ page: ChatPositions) {
                guard runtime.generation == epoch, room.id == runtime.activeRoom?.id, phase != .background,
                      page.memberRevision == team.memberRevision, runtime.activeRoom?.team?.membershipEpoch == team.membershipEpoch
                else { clear(); return }
                guard let stamp = service.accept(page) else { return }
                points = page.items
                lastUpdate = stamp
                staleMap = false
            }
            service.subscribe(api: runtime.api, roomID: room.id, receive: receive, revoked: clear)
            while !Task.isCancelled && epoch == runtime.generation {
                if service.needsSnapshot {
                    do {
                        let page: ChatPositions = try await runtime.api.get("teams/\(team.planId)/positions/")
                        guard !Task.isCancelled else { return }
                        receive(page)
                    } catch DestinationAPIError.http(let code, _) where [401,403,404,410].contains(code) {
                        clear(); return
                    } catch { staleMap = true }
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var teamMap: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            MapReader { reader in
                Map(initialPosition: .userLocation(fallback: .automatic)) {
                    if !denied { UserAnnotation() }
                    if let pin { Marker(label.isEmpty ? L10n.ui("选中位置") : label, coordinate: pin) }
                    if authorized {
                        ForEach(points) { member in
                            if !stoppedSessions.contains(member.id), (ChatDate.parse(member.expiresAt) ?? .distantPast) > clock.date {
                                Marker(member.author.name, coordinate: member.point.mapCoordinate).tint(.blue)
                            }
                        }
                    }
                }
                .mapControls { MapUserLocationButton(); MapCompass() }
                .onTapGesture { point in
                    guard picking && !sending else { return }
                    pin = reader.convert(point, from: .local)
                }
                .overlay(alignment: .topLeading) {
                    if staleMap || runtime.transportOffline {
                        Button { retry += 1 } label: {
                            Label(lastUpdate.map { L10n.ui("上次更新 ") + $0.formatted(date: .omitted, time: .standard) + L10n.ui(" · 重试") } ?? L10n.ui("刷新队员位置"), systemImage: "arrow.clockwise")
                        }.font(.caption).padding(10).background(.regularMaterial, in: Capsule()).padding(8)
                    } else if let lastUpdate {
                        Text(L10n.ui("更新于 ") + lastUpdate.formatted(date: .omitted, time: .standard))
                            .font(.caption).padding(8).background(.regularMaterial, in: Capsule()).padding(8)
                    }
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if !authorized {
            Text(L10n.ui("队伍状态已改变，请重新进入会话。")).padding()
        } else if picking {
            VStack(alignment: .leading, spacing: 8) {
                Text(pin == nil ? L10n.ui("轻点地图选点") : L10n.ui("发送后，队员可在聊天记录中查看精确坐标。")).font(.footnote)
                TextField(L10n.ui("位置名称（选填）"), text: $label).textFieldStyle(.roundedBorder)
                if label.unicodeScalars.count > 128 { Text(L10n.ui("位置名称过长")).font(.caption).foregroundStyle(.red) }
                HStack {
                    Button(L10n.ui("取消")) { picking = false; pin = nil; label = ""; problem = nil }.disabled(sending)
                    Spacer()
                    Button(L10n.ui("发送给队员")) { submitPin() }.buttonStyle(.borderedProminent)
                        .disabled(pin == nil || label.unicodeScalars.count > 128 || sending)
                }
            }.padding(.horizontal)
        } else if duration > 0 {
            ChatLocationAction(icon: "stop.fill", color: .red, title: L10n.ui("停止共享"),
                subtitle: ends.map { L10n.ui("仅队员可见 · 共享至 ") + $0.formatted(date: .omitted, time: .shortened) } ?? L10n.ui("正在准备共享…")) {
                stopSharing()
            }
        } else {
            if stopped {
                Text(runtime.stoppingLocation(stoppingEndpoint) ? L10n.ui("已停止上报，正在同步停止状态") : L10n.ui("已停止在本机共享"))
                    .foregroundStyle(.secondary).font(.footnote).padding(.horizontal)
            }
            if runtime.activeRoom?.chatHasPinTool == true {
                ChatLocationAction(icon: "mappin", color: .blue, title: L10n.ui("选择静态位置发送"),
                    subtitle: L10n.ui("在地图上选点，暂停定位也能使用。")) {
                    picking = true; problem = nil
                }
            }
            if runtime.activeRoom?.capabilities.contains("team_live") == true {
                ChatLocationAction(icon: "location.fill", color: .green, title: L10n.ui("实时共享位置"),
                    subtitle: L10n.ui("约每分钟更新，仅队员可见。离开本页或进入后台即停止。")) {
                    confirm = true; problem = nil
                }
            }
            if runtime.activeRoom?.chatHasPinTool != true && runtime.activeRoom?.capabilities.contains("team_live") != true {
                Text(L10n.ui("当前队伍暂未开放位置共享。")).font(.subheadline).foregroundStyle(.secondary).padding()
            }
        }
    }

    private func stopSharing() {
        if let activeLease { stoppedSessions.insert(activeLease) }
        if duration > 0 { stopped = true }
        duration = 0; ends = nil; takeover = false
    }

    private func stopAndClear() {
        stopSharing()
        points = []; lastUpdate = nil; pin = nil; label = ""; picking = false
    }

    private func updatePermission() {
        let auth = CLLocationManager().authorizationStatus
        denied = auth == .denied || auth == .restricted
        if denied { stopSharing() }
    }

    private func submitPin() {
        guard let pin, let route = room.team?.routeVersionId, !sending else { return }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = ChatPin(source: "manual", point: .selected(onMap: pin),
                            label: name.isEmpty ? "集合点" : name, sampledAt: Date().ISO8601Format(), routeVersionId: route)
        sending = true; problem = nil
        let epoch = runtime.generation
        Task {
            defer { sending = false }
            do {
                guard !runtime.transportOffline else { throw URLError(.notConnectedToInternet) }
                guard authorized, runtime.activeRoom?.chatHasPinTool == true, runtime.activeRoom?.team?.routeVersionId == route,
                      epoch == runtime.generation, picking, phase == .active else { throw ChatMapError.changed }
                try await runtime.send(ChatSend(clientMessageId: UUID().uuidString, kind: "team_pin", pin: value))
                guard authorized, epoch == runtime.generation, picking else { return }
                onSend()
                if !embedded { dismiss() }
            } catch { problem = ChatAttachmentLocation.problem(error) }
        }
    }

    private func share(_ minutes: Int) async {
        guard let team = room.team, let revision = team.memberRevision, let itinerary = team.itineraryRevision else {
            duration = 0; problem = ChatFailure.stale.localizedDescription; return
        }
        let probe = ChatLocationProbe()
        let api = runtime.api
        let path = "teams/\(team.planId)/live/"
        do {
            guard !runtime.transportOffline else { throw URLError(.notConnectedToInternet) }
            guard authorized, runtime.activeRoom?.capabilities.contains("team_live") == true else { throw ChatMapError.changed }
            let first = try await probe.sample()
            await runtime.flushAvatarStops()
            try Task.checkCancellation()
            guard duration == minutes, phase == .active, authorized else { throw ChatMapError.changed }
            let id = UUID().uuidString.lowercased()
            let input = ChatTeamStartBody(clientSessionId: id, takeover: takeover, policyVersion: 1, mode: "fixed",
                                          durationMinutes: minutes, memberRevision: revision, itineraryRevision: itinerary)
            let session: ChatSession = try await api.post(path, body: input, key: id)
            takeover = false
            activeLease = session.id
            let endpoint = path + session.id + "/"
            let deadline = try? ChatWire.date(session.leaseUntil)
            defer {
                stoppedSessions.insert(session.id)
                if activeLease == session.id { activeLease = nil }
                stoppingEndpoint = endpoint
                runtime.revokeTeamShare(endpoint, until: deadline ?? Date().addingTimeInterval(120))
            }
            guard let end = deadline else { throw ChatFailure.protocolMismatch }
            try Task.checkCancellation()
            ends = end
            var sequence = 0
            while end > Date(), !Task.isCancelled {
                let sample = sequence == 0 && abs(first.timestamp.timeIntervalSinceNow) < 15 ? first : try await probe.sample()
                try Task.checkCancellation()
                guard duration == minutes, phase == .active, authorized,
                      runtime.activeRoom?.capabilities.contains("team_live") == true else { throw ChatFailure.stale }
                sequence += 1
                let update = ChatTeamUpdateBody(generation: session.generation, seq: String(sequence),
                    sampledAt: sample.timestamp.ISO8601Format(), memberRevision: revision,
                    point: .init(lon: sample.coordinate.longitude, lat: sample.coordinate.latitude),
                    accuracyM: sample.horizontalAccuracy, stationary: false)
                let ack: ChatAccepted = try await api.put(endpoint, body: update)
                guard ack.accepted else { throw ChatFailure.stale }
                let seconds = min(end.timeIntervalSinceNow, Double(LocationSharingService.interval(session)))
                if seconds <= 0 { break }
                try await Task.sleep(for: .seconds(seconds))
            }
        } catch DestinationAPIError.http(409, "SESSION_CONFLICT") {
            if !Task.isCancelled { takeoverMinutes = minutes }
        } catch { if !Task.isCancelled { updatePermission(); problem = ChatAttachmentLocation.problem(error) } }
        if !Task.isCancelled { stopped = ends != nil; duration = 0; ends = nil; takeover = false }
    }
}
