import MapKit
import Observation

/// Owned by the conversation, so opening its timeline doesn't drop the lease.
@MainActor @Observable
final class ChatPublicShare {
    private(set) var request: UUID?
    private(set) var minutes = 0
    private(set) var mine: LivePerson?
    private(set) var deadline: Date?
    private(set) var geometry: HikingGeometry?
    private(set) var revision: Int?
    var warning: String?
    @ObservationIgnored private var upload: Task<Void, Never>?

    @ObservationIgnored private var cleanup: Task<Void, Never>?
    @ObservationIgnored private var uploading: UUID?

    // A navigation transition cancels the presenting page's SwiftUI tasks.
    // The lease belongs to the room and ends explicitly on exit or stop.
    func runIfNeeded(room: ChatRoom, runtime: ChatRuntime) {
        guard let token = request, uploading != token else { return }
        // Finish a previous lease before changing duration. Never take over
        // another device's live session to handle local settings changes.
        let previous = upload
        uploading = token
        upload = Task {
            await previous?.value
            await cleanup?.value
            guard !Task.isCancelled, request == token else { return }
            await run(token, room: room, runtime: runtime)
        }
    }

    func start(minutes: Int) {
        if request != nil {
            guard self.minutes != minutes else { return }
            stop()
        }
        self.minutes = minutes
        request = UUID()
    }

    func stop() {
        upload?.cancel()
        uploading = nil
        request = nil
        mine = nil
        deadline = nil
        geometry = nil
        revision = nil
    }

    func confirm(_ person: LivePerson, for token: UUID, until end: Date) {
        guard request == token else { return }
        var own = person
        own.isMine = true
        mine = own
        deadline = end
    }

    func visible(peers: [LivePerson], showPeers: Bool, now: Date) -> [LivePerson] {
        var result = showPeers ? peers.filter { $0.expiresAt > now } : []
        if let mine, mine.expiresAt > now {
            result.removeAll { $0.id == mine.id }
            result.append(mine)
        }
        return result
    }

    func identity(for room: ChatRoom, probe: ChatLocationProbe) async -> ChatPresenceInput {
        let unknown = ChatPresenceInput(identity: "unknown")
        guard let token = request, let revision, let geometry, room.boundaryRevision == revision,
              let deadline, deadline > Date(), mine != nil,
              let fix = try? await probe.sample(), request == token, deadline > Date() else { return unknown }
        let identity = ChatMapGeometry.identity(fix, geometry: geometry)
        if identity == "offsite" { stop() }
        guard identity != "unknown" else { return unknown }
        return ChatPresenceInput(identity: identity, boundaryRevision: revision,
                                 sampledAt: fix.timestamp.ISO8601Format(), consentVersion: 1)
    }

    func run(_ token: UUID, room: ChatRoom, runtime: ChatRuntime) async {
        guard request == token else { return }
        let api = runtime.api
        let probe = ChatLocationProbe()
        let path = "rooms/\(room.id)/avatar-shares/"
        defer { if request == token { stop() } }
        do {
            guard room.type == "destination", room.state == "open", room.capabilities.contains("avatar"),
                  let id = room.destinationId, let version = room.boundaryRevision else { throw ChatMapError.changed }
            let place = try await runtime.destinationAPI.destination(id)
            guard place.quality == "verified", place.boundaryRevision == version,
                  let shape = place.geometry else { throw ChatMapError.unavailable }
            let first = try await probe.sample()
            guard request == token, !Task.isCancelled else { return }
            guard ChatMapGeometry.identity(first, geometry: shape) == "onsite" else { throw ChatMapError.outside }
            let session: ChatSession = try await api.post(path, body: ChatAvatarStartBody(
                clientSessionId: token.uuidString, takeover: false, policyVersion: 1,
                boundaryRevision: version, durationMinutes: minutes))
            let endpoint = path + session.id + "/"
            defer {
                // The calling task is cancelled on stop. Cleanup needs its own lifetime.
                cleanup = Task {
                    for retry in 0...2 {
                        do {
                            let _: ChatAck = try await api.delete(endpoint)
                            return
                        } catch DestinationAPIError.http(404, _) { return }
                        catch {
                            if retry == 2 {
                                warning = "停止共享未获确认，已停止上传，服务器上的旧位置将在有效期结束后消失。"
                            } else { try? await Task.sleep(for: .seconds(1)) }
                        }
                    }
                }
            }
            guard request == token, !Task.isCancelled else { return }
            let end = try ChatWire.date(session.leaseUntil)
            var seq = 0
            while request == token, !Task.isCancelled, end > Date() {
                let fix = seq == 0 ? first : try await probe.sample()
                guard request == token, !Task.isCancelled, runtime.activeRoom?.id == room.id else { return }
                guard ChatMapGeometry.identity(fix, geometry: shape) == "onsite" else { throw ChatMapError.outside }
                seq += 1
                let input = ChatAvatarUpdateBody(generation: session.generation, seq: String(seq),
                    sampledAt: fix.timestamp.ISO8601Format(), areaKey: ChatMapGeometry.cell(fix.coordinate, anonymous: false),
                    boundaryRevision: version, accuracyBand: fix.horizontalAccuracy <= 50 ? "good" : "medium")
                let result: ChatAccepted = try await api.put(endpoint, body: input)
                guard request == token, !Task.isCancelled, result.accepted else { return }
                let author = result.ownAvatar?.author ?? runtime.messages.last(where: { $0.mine })?.author
                    ?? ChatAuthor(id: session.id, name: "我")
                // Older servers only acknowledge a grid cell. Never render a raw GPS fix as public.
                let center = result.ownAvatar?.center ?? ChatPoint(
                    lon: (floor(fix.coordinate.longitude * 400) + 0.5) / 400,
                    lat: (floor(fix.coordinate.latitude * 400) + 0.5) / 400)
                let expiry = try ChatWire.date(result.expiresAt)
                confirm(LivePerson(id: session.id, author: author, area: "我的公开位置",
                    coordinate: .init(latitude: center.lat, longitude: center.lon),
                    avatarRevision: author.avatarRevision ?? author.avatarUrl ?? "", sampledAt: fix.timestamp, expiresAt: expiry),
                    for: token, until: end)
                revision = version
                geometry = shape
                let delay = min(Double(max(5, session.intervalSeconds)), end.timeIntervalSinceNow)
                if delay <= 0 { return }
                try await Task.sleep(for: .seconds(delay))
            }
        } catch {
            if request == token && !Task.isCancelled { warning = error.localizedDescription }
        }
    }
}
