import MapKit
import SwiftUI

/// A foreground-only session. Coordinates never enter the chat outbox or the attachment draft.
struct ChatTeamLocationView: View {
    let room: ChatRoom
    let onSend: () -> Void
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
    var body: some View {
        VStack(spacing: 16) {
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                Map {
                    UserAnnotation()
                    ForEach(points) { member in
                        if !stoppedSessions.contains(member.id), (ChatDate.parse(member.expiresAt) ?? .distantPast) > clock.date {
                            Marker(member.author.name, coordinate: CLLocationCoordinate2D(latitude: member.point.lat, longitude: member.point.lon))
                        }
                    }
                }.mapControls { MapUserLocationButton(); MapCompass() }
                if let lastUpdate {
                    Text((staleMap || runtime.transportOffline ? "连接中断 · 最后更新 " : "更新于 ") +
                         lastUpdate.formatted(date: .omitted, time: .standard))
                        .foregroundStyle(.secondary).font(.caption)
                } else if staleMap { Label("暂时无法获取队员位置", systemImage: "wifi.slash").font(.caption) }
                if let ends, duration > 0 {
                    Text("共享至 " + ends.formatted(date: .omitted, time: .shortened)).font(.headline)
                }
            }
            if duration > 0 {
                Button("停止共享", role: .destructive) { duration = 0; stopped = true }.buttonStyle(.bordered)
            } else {
                if stopped {
                    Text(runtime.stoppingLocation(stoppingEndpoint) ? "已停止上报，正在同步停止状态" : "已停止在本机共享")
                        .foregroundStyle(.secondary)
                }
                if room.chatHasPinTool {
                    Button("选择静态位置发送", systemImage: "mappin.and.ellipse") { picking = true }.disabled(sending)
                }
                if room.capabilities.contains("team_live") {
                    Button("实时共享位置", systemImage: "location.fill") { confirm = true }.buttonStyle(.borderedProminent)
                }
            }
            Text("仅队员可见。实时位置约每分钟更新，离开本页或进入后台即停止。").font(.footnote)
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
        }.padding(.bottom)
        .sheet(isPresented: $picking) {
            if let route = room.team?.routeVersionId {
                ChatPinPicker(route: route) { pin in
                    sending = true
                    Task {
                        defer { sending = false }
                        do {
                            guard room.id == runtime.activeRoom?.id, !runtime.transportOffline else { throw ChatFailure.stale }
                            try await runtime.send(ChatSend(clientMessageId: UUID().uuidString, kind: "team_pin", pin: pin))
                            onSend(); dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }
            }
        }
        .confirmationDialog("与当前队员共享精确位置，最晚到行程结束", isPresented: $confirm, titleVisibility: .visible) {
            Button("15 分钟") { duration = 15 }
            Button("1 小时") { duration = 60 }
            Button("4 小时") { duration = 240 }
        }
        .confirmationDialog("另一台设备正在共享，是否在此设备接管？", isPresented: Binding(
            get: { takeoverMinutes > 0 }, set: { if !$0 { takeoverMinutes = 0 } }
        ), titleVisibility: .visible, presenting: takeoverMinutes > 0 ? takeoverMinutes : nil) { minutes in
            Button("接管位置共享") { takeover = true; duration = minutes }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: phase) { _, value in
            if value == .background { duration = 0; points = []; lastUpdate = nil }
        }
        .task(id: duration) { if duration > 0 { await share(duration) } }
        .task(id: phase) {
            guard let team = room.team, phase == .active, room.capabilities.contains("team_live") else { return }
            let service = LocationSharingService()
            let epoch = runtime.generation
            defer { service.stop() }
            @MainActor func clear() {
                points = []; lastUpdate = nil; staleMap = true; duration = 0
            }
            @MainActor func receive(_ page: ChatPositions) {
                guard runtime.generation == epoch, room.id == runtime.activeRoom?.id, phase == .active,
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
        .chatNotice($problem)
    }

    private func share(_ minutes: Int) async {
        guard let team = room.team, let revision = team.memberRevision, let itinerary = team.itineraryRevision else {
            duration = 0; problem = ChatFailure.stale.localizedDescription; return
        }
        let probe = ChatLocationProbe()
        let api = runtime.api
        let path = "teams/\(team.planId)/live/"
        do {
            await runtime.flushAvatarStops()
            try Task.checkCancellation()
            let id = UUID().uuidString.lowercased()
            let input = ChatTeamStartBody(clientSessionId: id, takeover: takeover, policyVersion: 1, mode: "fixed",
                                          durationMinutes: minutes, memberRevision: revision, itineraryRevision: itinerary)
            let session: ChatSession = try await api.post(path, body: input, key: id)
            takeover = false
            let endpoint = path + session.id + "/"
            let deadline = try? ChatWire.date(session.leaseUntil)
            defer {
                stoppedSessions.insert(session.id)
                stoppingEndpoint = endpoint
                runtime.revokeTeamShare(endpoint, until: deadline ?? Date().addingTimeInterval(120))
            }
            guard let end = deadline else { throw ChatFailure.protocolMismatch }
            ends = end
            var sequence = 0
            while end > Date(), !Task.isCancelled {
                let sample = try await probe.sample()
                try Task.checkCancellation()
                guard duration == minutes, phase == .active, room.id == runtime.activeRoom?.id,
                      runtime.activeRoom?.team?.membershipEpoch == team.membershipEpoch else { throw ChatFailure.stale }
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
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        if !Task.isCancelled { duration = 0; stopped = true; ends = nil; takeover = false }
    }
}
