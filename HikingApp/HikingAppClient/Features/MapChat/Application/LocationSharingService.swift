import CoreLocation

/// One subscription per map session. A room-bound ticket keeps team GPS independent
/// of the chat room. ChatSocket owns transport, heartbeat and reconnect backoff.
@MainActor
final class LocationSharingService {
    private var socket: ChatSocket?
    private var generation = UUID()
    private var newest = Date.distantPast
    private var lastPush = Date.distantPast
    private var sample: CLLocation?
    private var sent = Date.distantPast
    private var nextUpload = Date.distantPast
    private(set) var connected = false

    static func interval(_ session: ChatSession) -> Int { max(60, session.intervalSeconds) }

    func observe(_ fix: CLLocation?) {
        guard let fix else { sample = nil; return }
        guard fix.timestamp > (sample?.timestamp ?? .distantPast),
              CLLocationCoordinate2DIsValid(fix.coordinate),
              fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 100 else { return }
        sample = fix
    }

    func beginUploads() {
        sent = .distantPast
        nextUpload = .distantPast
    }

    func takeSample(for session: ChatSession, at now: Date = Date()) -> CLLocation? {
        guard let sample, now >= nextUpload, sample.timestamp > sent,
              (-10...30).contains(now.timeIntervalSince(sample.timestamp)) else { return nil }
        nextUpload = now.addingTimeInterval(Double(Self.interval(session)))
        sent = sample.timestamp
        return sample
    }

    func subscribe(api: ChatAPI, roomID: String, receive: @escaping (ChatPositions) -> Void,
                   revoked: @escaping () -> Void) {
        var buffer = PositionBuffer<ChatTeamPoint>()
        listen(api: api, roomID: roomID, revoked: revoked) { frame in
            guard frame.type == "team.positions", var page = frame.positions,
                  let rows = buffer.apply(frame, items: page.items) else { return false }
            page.items = rows
            receive(page)
            return true
        }
    }

    func monitorAvatars(api: ChatAPI, roomID: String, receive: @escaping (ChatAvatars) -> Void,
                        failed: @escaping (Bool) -> Void) async {
        var buffer = PositionBuffer<ChatAvatar>()
        listen(api: api, roomID: roomID, revoked: { failed(true) }) { [weak self] frame in
            guard frame.type == "avatar.positions", var page = frame.avatars,
                  let rows = buffer.apply(frame, items: page.items),
                  self?.acceptTime(page.serverTime) != nil else { return false }
            page.items = rows
            receive(page)
            return true
        }
        defer { stop() }
        try? await Task.sleep(for: .seconds(5))
        while !Task.isCancelled, socket != nil {
            if !api.availability.backgrounded && needsSnapshot {
                do {
                    let page: ChatAvatars = try await api.get("rooms/\(roomID)/avatar-shares/")
                    guard !Task.isCancelled, socket != nil else { return }
                    if acceptTime(page.serverTime) != nil { receive(page) }
                } catch {
                    guard !Task.isCancelled else { return }
                    if case DestinationAPIError.http(400..<500, _) = error { failed(true); return }
                    failed(false)
                }
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func listen(api: ChatAPI, roomID: String, revoked: @escaping () -> Void,
                        receive: @escaping (ChatFrame) -> Bool) {
        stop()
        let token = generation
        let feed = ChatSocket(api: api, room: nil, after: "0", positionRoom: roomID)
        socket = feed
        feed.start { [weak self] frame in
            guard let self, token == generation else { return }
            if frame.type == "disconnected" { connected = false; return }
            guard frame.roomId == roomID else { return }
            switch frame.type {
            case "team.positions", "avatar.positions":
                if receive(frame) {
                    connected = true
                    lastPush = Date()
                }
            case "access.revoked":
                stop()
                revoked()
            case "resync_required": connected = false
            default: break
            }
        }
    }

    func stop() {
        generation = UUID()
        socket?.stop()
        socket = nil
        connected = false
        newest = .distantPast
        lastPush = .distantPast
    }

    var needsSnapshot: Bool { !connected || Date().timeIntervalSince(lastPush) >= 90 }

    // A delayed HTTP response must never restore a point removed by a newer push.
    func accept(_ page: ChatPositions) -> Date? {
        acceptTime(page.serverTime)
    }

    private func acceptTime(_ timestamp: String) -> Date? {
        guard let date = try? ChatWire.date(timestamp), date > newest else { return nil }
        newest = date
        return date
    }
}

/// Publish only after the last chunk, never a partial set of map annotations.
struct PositionBuffer<Row: Identifiable> where Row.ID == String {
    private var rows: [String: Row] = [:]

    mutating func apply(_ frame: ChatFrame, items: [Row]) -> [Row]? {
        if frame.reset == true { rows.removeAll(keepingCapacity: true) }
        for id in frame.removed ?? [] { rows.removeValue(forKey: id) }
        for row in items { rows[row.id] = row }
        return frame.more == true ? nil : Array(rows.values)
    }
}
