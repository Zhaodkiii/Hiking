import CoreLocation
import Observation

/// Ephemeral interaction state only. Never writes chat data to the track or
/// creates another recorder. ChatRuntime owns the one current room and drafts.
@MainActor @Observable
final class RecordingLiveSession {
    let session = ConversationSession()
    let selection = LiveAvatarLayer(load: { _ in nil })
    private(set) var roomID: String?
    private(set) var title = ""
    private(set) var entering = false
    private(set) var connectionDelayed = false
    private var peers: [LivePerson] = []
    private var now = Date()
    private var generation = UUID()
    @ObservationIgnored private weak var runtime: ChatRuntime?
    @ObservationIgnored private var offset: TimeInterval = 0
    var showingChat = false
    var composing = false
    var commentsEnabled = true
    var choosing = false
    var showingPeople = false
    var confirmingExit = false
    var mention: String?
    var notice: String?
    var member: ChatAuthor?
    var privateRoom: ChatRoom?
    var pendingMember: ChatAuthor?
    var pendingPrivateRoom: ChatRoom?
    var joined: Bool { roomID != nil }
    var presenting: Bool {
        choosing || showingPeople || showingChat || confirmingExit || member != nil ||
            privateRoom != nil || pendingPrivateRoom != nil || pendingMember != nil || notice != nil
    }
    var sharing: ChatPublicShare { session.sharing }
    var room: ChatRoom? {
        guard let room = runtime?.activeRoom, room.id == roomID, room.type == "destination" else { return nil }
        return room
    }
    var people: [LivePerson] {
        guard let room, room.state == "open", room.capabilities.contains("avatar") else { return [] }
        return sharing.visible(peers: peers, showPeers: true, now: now)
    }

    init() { session.managedByRecording = true }

    func enter(_ place: ChatDiscovery, runtime: ChatRuntime) async throws {
        guard !entering, runtime.destinationAPI.accountID != nil else { throw DestinationAPIError.signIn }
        if room?.id == place.id { choosing = false; return }
        clearRoom()
        self.runtime = runtime
        entering = true
        let key = generation
        defer { if generation == key { entering = false } }
        do {
            if runtime.disabled { await runtime.retryService() }
            guard key == generation, !Task.isCancelled else { throw CancellationError() }
            try await runtime.open(roomID: place.id)
            guard key == generation, !Task.isCancelled else { throw CancellationError() }
            guard let opened = runtime.activeRoom, opened.id == place.id,
                  opened.type == "destination", opened.destinationId == place.destinationId else {
                throw ChatFailure.protocolMismatch
            }
            title = opened.title
            roomID = place.id
            choosing = false
        } catch {
            if generation == key, runtime.activeRoom?.id == place.id { runtime.close() }
            throw error
        }
    }

    var hasUnsentPhoto: Bool {
        guard let roomID, let draft = runtime?.imageDraft(for: roomID) else { return false }
        return draft.phase != .sending
    }

    func discardPhoto() {
        if let roomID, hasUnsentPhoto { runtime?.removeImage(in: roomID) }
    }

    func leave() {
        choosing = false
        confirmingExit = false
        clearRoom()
        runtime = nil
    }

    private func clearRoom() {
        generation = UUID()
        sharing.stop()
        if entering || joined && (runtime?.activeRoom == nil || runtime?.activeRoom?.id == roomID) {
            runtime?.close()
        }
        showingChat = false
        composing = false
        commentsEnabled = true
        session.draftReply = nil
        session.focusMessage = nil
        mention = nil
        member = nil
        privateRoom = nil
        pendingPrivateRoom = nil
        pendingMember = nil
        selection.dismiss()
        showingPeople = false
        peers = []
        now = .now
        offset = 0
        roomID = nil
        title = ""
        connectionDelayed = false
        entering = false
    }

    func suspend() {
        sharing.stop()
        peers = []
        selection.dismiss()
        showingPeople = false
    }

    func showPeople(_ members: [LivePerson]) {
        let ids = Set(members.map(\.id))
        let visible = people.filter { ids.contains($0.id) }
        guard !visible.isEmpty else { return }
        selection.show(visible)
        showingPeople = true
    }

    private func refreshSelection() {
        guard showingPeople else { return }
        let ids = Set(selection.selection.map(\.id))
        let visible = people.filter { ids.contains($0.id) }
        if visible.isEmpty { showingPeople = false }
        else { selection.show(visible) }
    }

    func monitor() async {
        guard let runtime, let room else { suspend(); return }
        guard room.capabilities.contains("avatar"), room.state == "open" else { suspend(); return }
        let key = generation
        var revision = -1
        var nextPoll = Date.distantPast
        while !Task.isCancelled, generation == key, runtime.activeRoom?.id == room.id {
            if Date() >= nextPoll || revision != runtime.updateRevision {
                nextPoll = Date.now.addingTimeInterval(5)
                revision = runtime.updateRevision
                do {
                    let page: ChatAvatars = try await runtime.api.get("rooms/\(room.id)/avatar-shares/")
                    guard generation == key, !Task.isCancelled, runtime.activeRoom?.id == room.id else { return }
                    offset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
                    peers = try page.items.map { row in
                        LivePerson(id: row.id, author: row.author, area: row.label,
                                   coordinate: .init(latitude: row.center.lat, longitude: row.center.lon),
                                   avatarRevision: row.author.avatarRevision ?? row.author.avatarUrl ?? "",
                                   sampledAt: try ChatWire.date(row.sampledAt), expiresAt: try ChatWire.date(row.expiresAt),
                                   outing: row.outing)
                    }
                    connectionDelayed = false
                } catch {
                    guard generation == key, !Task.isCancelled else { return }
                    connectionDelayed = true
                    if runtime.isRevocation(error) { suspend(); return }
                }
            }
            now = Date().addingTimeInterval(offset)
            peers.removeAll { $0.expiresAt <= now }
            refreshSelection()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

extension ChatDiscovery {
    /// Only discovery gets the rounded centre. The server accounts for its rounding radius.
    static func nearbyQuery(_ location: CLLocation?, now: Date = .now) -> String? {
        guard let location, CLLocationCoordinate2DIsValid(location.coordinate),
              abs(location.timestamp.timeIntervalSince(now)) <= 30,
              location.horizontalAccuracy > 0, location.horizontalAccuracy <= 1_000 else { return nil }
        return String(format: "%.4f,%.4f,%.0f", locale: Locale(identifier: "en_US_POSIX"),
                      location.coordinate.longitude, location.coordinate.latitude,
                      ceil(location.horizontalAccuracy))
    }
}
