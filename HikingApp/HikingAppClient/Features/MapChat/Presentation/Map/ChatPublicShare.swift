import MapKit
import Observation

/// Owned by the conversation, so opening its timeline doesn't drop the lease.
@MainActor @Observable
final class ChatPublicShare {
    private(set) var request: UUID?
    private(set) var mine: LivePerson?
    private(set) var deadline: Date?
    private(set) var geometry: HikingGeometry?
    private(set) var revision: Int?
    var warning: String?
    @ObservationIgnored private var upload: Task<Void, Never>?
    @ObservationIgnored private var uploading: UUID?
    @ObservationIgnored private var lease: (endpoint: String, runtime: ChatRuntime)?

    // A navigation transition cancels the presenting page's SwiftUI tasks.
    // The lease belongs to the room and ends explicitly on exit or stop.
    func runIfNeeded(room: ChatRoom, runtime: ChatRuntime) {
        guard room.teamEnded != true else { stop(); return }
        guard let token = request, uploading != token else { return }
        // Serialise rapid off/on taps. The old task must first register its
        // revocation, even if its POST completed after the switch was turned off.
        runtime.ownAvatarShare(self)
        let previous = upload
        uploading = token
        upload = Task {
            await previous?.value
            await runtime.flushAvatarStops()
            guard !Task.isCancelled, request == token else { return }
            await run(token, room: room, runtime: runtime)
        }
    }

    func start() {
        guard request == nil else { return }
        warning = nil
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
        // Revoke now, even if an in-flight PUT or a location request has
        // not completed. Its late response cannot reactivate the local token.
        if let lease {
            self.lease = nil
            lease.runtime.revokeAvatar(lease.endpoint, owner: self)
        }
    }

    func acceptLease(_ endpoint: String, for token: UUID, runtime: ChatRuntime) -> Bool {
        guard request == token else {
            runtime.revokeAvatar(endpoint, owner: self)
            return false
        }
        lease = (endpoint, runtime)
        return true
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

    func confirmedIdentity(for room: ChatRoom, now: Date = Date()) -> ChatPresenceInput {
        guard request != nil, let mine, let revision, room.boundaryRevision == revision,
              let deadline, deadline > now, mine.expiresAt > now,
              (0..<60).contains(now.timeIntervalSince(mine.sampledAt)) else {
            return ChatPresenceInput(identity: "unknown")
        }
        return ChatPresenceInput(identity: "onsite", boundaryRevision: revision,
                                 sampledAt: mine.sampledAt.ISO8601Format(), consentVersion: 1)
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
            guard runtime.destinationAPI.accountID != nil, runtime.activeRoom?.id == room.id,
                  room.type == "destination", room.state == "open" else { throw ChatMapError.changed }
            guard let id = room.destinationId, let version = room.boundaryRevision else {
                throw ChatMapError.unavailable
            }
            guard room.capabilities.contains("avatar") else { throw ChatMapError.changed }
            let place = try await runtime.destinationAPI.destination(id, exactBoundary: true)
            guard place.quality == "verified", place.boundaryRevision == version,
                  let shape = place.geometry else { throw ChatMapError.unavailable }
            guard request == token, !Task.isCancelled else { return }
            let first = try await probe.sample()
            guard request == token, !Task.isCancelled else { return }
            guard ChatMapGeometry.identity(first, geometry: shape) == "onsite" else { throw ChatMapError.outside }
            // A cancelled URLSession POST could hide a lease already created by
            // the server. Finish receiving its ID. No sample is uploaded until
            // the new token and current room have been checked again below.
            let body = ChatAvatarStartBody(clientSessionId: token.uuidString, takeover: false,
                                           policyVersion: 1, boundaryRevision: version)
            let session: ChatSession = try await Task { try await api.post(path, body: body) }.value
            let endpoint = path + session.id + "/"
            guard acceptLease(endpoint, for: token, runtime: runtime), !Task.isCancelled else { return }
            var end = try ChatWire.date(session.leaseUntil)
            var seq = 0
            while request == token, !Task.isCancelled {
                guard end > Date() else { throw ChatMapError.changed }
                let fix = seq == 0 ? first : try await probe.sample()
                guard request == token, !Task.isCancelled, runtime.activeRoom?.id == room.id else { return }
                guard ChatMapGeometry.identity(fix, geometry: shape) == "onsite" else { throw ChatMapError.outside }
                seq += 1
                let input = ChatAvatarUpdateBody(generation: session.generation, seq: String(seq),
                    sampledAt: fix.timestamp.ISO8601Format(), areaKey: ChatMapGeometry.cell(fix.coordinate, anonymous: false),
                    boundaryRevision: version, accuracyBand: fix.horizontalAccuracy <= 50 ? "good" : "medium")
                let result: ChatAccepted = try await api.put(endpoint, body: input)
                guard request == token, !Task.isCancelled, runtime.activeRoom?.id == room.id else { return }
                guard result.accepted else { throw ChatMapError.changed }
                end = try ChatWire.date(result.leaseUntil)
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
                let delay = min(Double(LocationSharingService.interval(session)), end.timeIntervalSinceNow)
                guard delay > 0 else { throw ChatMapError.changed }
                try await Task.sleep(for: .seconds(delay))
            }
        } catch {
            if request == token && !Task.isCancelled { warning = error.localizedDescription }
        }
    }
}
