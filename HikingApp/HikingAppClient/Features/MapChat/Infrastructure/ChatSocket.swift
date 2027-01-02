import Foundation

nonisolated struct ChatFrame: Codable, Sendable {
    var type: String
    var id: String = UUID().uuidString.lowercased()
    var kind: String? = nil
    var eventRef: String? = nil
    var routeRef: String? = nil
    var bindingRev: String? = nil
    var scene: String? = nil
    var group: String? = nil
    var changeRev: String? = nil
    var readThrough: String? = nil
    var contactId: String? = nil
    var relationRevision: Int? = nil
    var ticket: String? = nil
    var roomId: String? = nil
    var after: String? = nil
    var visibilityRevision: Int? = nil
    var heartbeatSeconds: Int? = nil
    var privateRevision: String? = nil
    var watermark: String? = nil
    var event: ChatEvent? = nil
    var clientMessageId: String? = nil
    var positionsOnly: Bool? = nil
    var positions: ChatPositions? = nil
    var avatars: ChatAvatars? = nil
    var reset: Bool? = nil
    var more: Bool? = nil
    var removed: [String]? = nil
}

@MainActor
final class ChatSocket {
    private let api: ChatAPI
    private var room: ChatRoom?
    private var authenticated = false
    private var subscription: Task<Void, Never>?

    func select(_ target: ChatRoom?, after: String) {
        let old = room
        room = target
        self.after = after
        guard positionRoom == nil, authenticated, let socket, old?.id != target?.id ||
                old?.visibilityRevision != target?.visibilityRevision else { return }
        let previous = subscription
        subscription = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.socket === socket, !Task.isCancelled else { return }
            do {
                if let target {
                    try await send(ChatFrame(type: "subscribe", roomId: target.id, after: after,
                                             visibilityRevision: target.visibilityRevision), to: socket)
                } else if let old {
                    try await send(ChatFrame(type: "unsubscribe", roomId: old.id), to: socket)
                }
            } catch {
                socket.cancel(with: .goingAway, reason: nil)
            }
        }
    }
    private let positionRoom: String?
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var probe: Task<Void, Never>?
    private var probeID: String?
    private var lastResponse = Date()
    var after: String

    init(api: ChatAPI, room: ChatRoom?, after: String, positionRoom: String? = nil) {
        self.positionRoom = positionRoom
        self.api = api
        self.room = room
        self.after = after
    }

    /// The gateway mounts HTTP and WS below the same path. The server ticket normally
    /// carries its internal route, but a gateway may already have prepended the mount.
    nonisolated static func endpoint(baseURL: URL, socketPath: String) throws -> URL {
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              parts.host != nil, parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme)
        else { throw ChatFailure.protocolMismatch }
        let route = "/ws/v1/hiking/map-chat/"
        let mount = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let mountedRoute = mount.isEmpty ? route : "/" + mount + route
        guard socketPath == route || socketPath == mountedRoute else { throw ChatFailure.protocolMismatch }
        parts.scheme = scheme == "https" ? "wss" : "ws"
        parts.percentEncodedPath = mountedRoute
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url else { throw ChatFailure.protocolMismatch }
        return url
    }

    func stop() {
        api.availability.sockets.remove(self)
        loop?.cancel()
        loop = nil
        disconnect()
    }

    private func disconnect() {
        authenticated = false
        cancelProbe()
        subscription?.cancel()
        subscription = nil
        heartbeat?.cancel()
        heartbeat = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    func cancelProbe() {
        probe?.cancel()
        probe = nil
        probeID = nil
    }

    // Use the existing authenticated heartbeat so the server also validates
    // room access and returns a watermark for missed messages.
    func checkAfterResume() {
        guard authenticated, let socket, probe == nil else { return }
        probe = Task { [weak self] in
            guard let self else { return }
            do {
                await subscription?.value
                guard !Task.isCancelled, self.socket === socket else { return }
                let frame = ping()
                probeID = frame.id
                try await send(frame, to: socket)
                try await Task.sleep(for: .seconds(6))
                guard probeID == frame.id else { return }
            } catch {
                guard !Task.isCancelled else { return }
            }
            if self.socket === socket { socket.cancel(with: .goingAway, reason: nil) }
        }
    }

    private func ping() -> ChatFrame {
        ChatFrame(type: "ping", roomId: positionRoom ?? room?.id, after: room == nil ? nil : after)
    }

    func start(receive: @escaping @MainActor (ChatFrame) async -> Void) {
        stop()
        api.availability.sockets.add(self)
        loop = Task { [weak self] in
            var delay = 1
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    // A broken socket must not start a new login while suspended.
                    while api.availability.backgrounded {
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    try Task.checkCancellation()
                    let ticket: ChatTicket = try await api.post("realtime-tickets/", body: ChatTicketBody(roomId: positionRoom))
                    try Task.checkCancellation()
                    let url = try Self.endpoint(baseURL: api.client.baseURL, socketPath: ticket.socketPath)
                    let task = URLSession.shared.webSocketTask(with: url)
                    task.maximumMessageSize = 1_048_576
                    socket = task
                    task.resume()
                    try await send(ChatFrame(type: "auth", ticket: ticket.ticket, positionsOnly: positionRoom == nil ? nil : true), to: task)
                    watch(task, interval: 10)
                    while !Task.isCancelled {
                        let frame = try await read(task)
                        try Task.checkCancellation()
                        lastResponse = Date()
                        switch frame.type {
                        case "pong":
                            if probeID == frame.id { cancelProbe() }
                        case "ready":
                            authenticated = true
                            delay = 1
                            watch(task, interval: min(60, max(5, frame.heartbeatSeconds ?? 25)))
                            if let room {
                                try await send(ChatFrame(type: "subscribe", roomId: room.id, after: after,
                                                         visibilityRevision: room.visibilityRevision), to: task)
                            }
                        case "error": throw ChatFailure.protocolMismatch
                        default: break
                        }
                        await receive(frame)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    disconnect()
                    guard !api.availability.disabled else { return }
                    await receive(ChatFrame(type: "disconnected"))
                    try? await Task.sleep(for: .milliseconds(Int.random(in: 500...delay * 1000)))
                    delay = min(30, delay * 2)
                }
            }
        }
    }

    private func watch(_ task: URLSessionWebSocketTask, interval: Int) {
        heartbeat?.cancel()
        lastResponse = Date()
        heartbeat = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(interval))
                    guard let self else { return }
                    if api.availability.backgrounded || probe != nil { continue }
                    guard Date().timeIntervalSince(lastResponse) < Double(interval * 2) else { throw URLError(.timedOut) }
                    await subscription?.value
                    try await send(ping(), to: task)
                }
            } catch {
                if !Task.isCancelled { task.cancel(with: .goingAway, reason: nil) }
            }
        }
    }

    private func send(_ frame: ChatFrame, to task: URLSessionWebSocketTask) async throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try await task.send(.string(String(decoding: encoder.encode(frame), as: UTF8.self)))
    }

    private func read(_ task: URLSessionWebSocketTask) async throws -> ChatFrame {
        let bytes: Data
        switch try await task.receive() {
        case .data(let data): bytes = data
        case .string(let string): bytes = Data(string.utf8)
        @unknown default: throw ChatFailure.protocolMismatch
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(ChatFrame.self, from: bytes)
    }
}
