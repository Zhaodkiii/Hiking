import Foundation
import Observation

/// Reuse the application's refresh, token/account check, envelope and snake-case codecs.
@MainActor
struct ChatAPI {
    @MainActor final class Availability {
        var disabled = false
        var localOnly = false
        // Shared only by the runtime's chat and position feeds for this account.
        let sockets = NSHashTable<ChatSocket>.weakObjects()
        var backgrounded = false
        var epoch = UUID()
        var onDisable: (() -> Void)?
    }
    let availability = Availability()
    let client: DestinationAPI
    typealias Exchange = @MainActor (_ method: String, _ path: String, _ query: [String: String?],
                                      _ body: Data?, _ key: String) async throws -> Data
    private let exchange: Exchange?

    init(api: DestinationAPI, exchange: Exchange? = nil) {
        self.client = api
        self.exchange = exchange
    }

    private func request<T: Decodable, B: Encodable>(_ path: String, method: String, query: [String: String?] = [:],
                                                      body: B?, key: String = UUID().uuidString) async throws -> T {
        // Never block explicit removal/stop requests when the service is read-disabled.
        let exempt = method == "DELETE" || path.hasPrefix("me/location-cleanups/") ||
            path.hasPrefix("me/cases/") || path.hasPrefix("me/appeals/") || path.hasSuffix("/reports/")
        if availability.localOnly {
            if path != "client-diagnostics/" { ChatDiagnostics.shared.record(.localOnly, api: client) }
            throw URLError(.notConnectedToInternet)
        }
        if availability.disabled && !exempt { throw ChatFailure.disabled }
        let epoch = availability.epoch
        do {
            return try await exchangeRequest(path, method: method, query: query, body: body, key: key)
        } catch DestinationAPIError.http(503, "IM_DISABLED") {
            if epoch == availability.epoch && !availability.disabled {
                availability.disabled = true
                availability.onDisable?()
            }
            throw ChatFailure.disabled
        }
    }

    private func exchangeRequest<T: Decodable, B: Encodable>(_ path: String, method: String,
            query: [String: String?], body: B?, key: String) async throws -> T {
        if let exchange {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let data = try await exchange(method, path, query, body.map(encoder.encode), key)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: data)
        }
        return try await client.send("map-chat/" + path, method: method, query: query, body: body, authenticated: true, key: key)
    }

    func get<T: Decodable>(_ path: String, query: [String: String?] = [:]) async throws -> T {
        try await request(path, method: "GET", query: query,
                              body: nil as [String: String]?)
    }

    func post<T: Decodable, B: Encodable>(_ path: String, body: B, key: String? = nil) async throws -> T {
        // The server rejects a request whose command UUID differs from its idempotency key.
        let commandKey: String? = switch body {
        case let value as ChatSend: value.clientMessageId
        case let value as ChatAllocateMediaBody: value.clientMediaId
        case let value as ChatReportBody: value.clientRequestId
        case let value as ChatStartCleanupBody: value.clientRequestId
        default: nil
        }
        return try await request(path, method: "POST", body: body, key: commandKey ?? key ?? UUID().uuidString)
    }

    func post<T: Decodable>(_ path: String) async throws -> T {
        try await post(path, body: [String: String]())
    }

    func put<T: Decodable, B: Encodable>(_ path: String, body: B) async throws -> T {
        try await request(path, method: "PUT", body: body)
    }

    func put<T: Decodable>(_ path: String) async throws -> T {
        try await put(path, body: [String: String]())
    }

    func patch<T: Decodable, B: Encodable>(_ path: String, body: B, key: String = UUID().uuidString) async throws -> T {
        try await request(path, method: "PATCH", body: body, key: key)
    }

    func delete<T: Decodable, B: Encodable>(_ path: String, body: B) async throws -> T {
        try await request(path, method: "DELETE", body: body)
    }

    func delete<T: Decodable>(_ path: String, query: [String: String?]) async throws -> T {
        try await request(path, method: "DELETE", query: query, body: nil as [String: String]?)
    }

    func delete<T: Decodable>(_ path: String) async throws -> T {
        try await request(path, method: "DELETE", body: nil as [String: String]?)
    }
}

nonisolated enum ChatFailure: LocalizedError {
    case disabled, storage, protocolMismatch, image, permission, stale, upload, rejected
    var errorDescription: String? {
        switch self {
        case .disabled: L10n.ui("聊天服务暂未开放。")
        case .storage: L10n.ui("聊天记录保存失败，请检查设备空间并解锁设备。")
        case .protocolMismatch: L10n.ui("消息数据异常，请稍后重试。")
        case .image: L10n.ui("无法处理此图片，请换一张静态图片。")
        case .permission: L10n.ui("当前没有此会话的发送权限。")
        case .stale: L10n.ui("会话已变化，请重新进入。")
        case .upload: L10n.ui("图片上传失败，请重试。")
        case .rejected: L10n.ui("消息发送失败。")
        }
    }
}

nonisolated enum ChatWire {
    static func sequence(_ raw: String) throws -> Int64 {
        guard let value = Int64(raw), value >= 0, String(value) == raw else { throw ChatFailure.protocolMismatch }
        return value
    }

    static func date(_ raw: String) throws -> Date {
        if let value = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) { return value }
        return try Date.ISO8601FormatStyle().parse(raw)
    }

    static func milliseconds(_ date: Date = Date()) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }
}

extension ChatAPI {
    private struct SyncQuery: Encodable {
        let mode: String
        let token, cursor: String?
        let roomIds: [String]?
        let requestId = UUID().uuidString
    }

    func syncInbox(mode: String, token: String? = nil, cursor: String? = nil,
                   roomIds: [String]? = nil) async throws -> ChatInboxSync {
        let query = SyncQuery(mode: mode, token: token, cursor: cursor, roomIds: roomIds)
        return try await post("inbox/sync/", body: query, key: query.requestId)
    }

    private struct SearchQuery: Encodable {
        let q: String
        let day: String?
        let authorScope: String
        let mediaOnly, locationOnly: Bool
        let cursor, placeId: String?
    }

    func searchMessages(roomId: String, q: String, day: String? = nil, authorScope: String = "all",
                        mediaOnly: Bool = false, locationOnly: Bool = false, cursor: String? = nil,
                        placeId: String? = nil) async throws -> ChatHistory {
        let query = SearchQuery(q: q, day: day, authorScope: authorScope, mediaOnly: mediaOnly,
                                locationOnly: locationOnly, cursor: cursor, placeId: placeId)
        return try await post("rooms/\(roomId)/message-search/", body: query)
    }
}

/// Only fixed categories, numeric errors, time and random correlation IDs may leave the device.
@MainActor @Observable
final class ChatDiagnostics {
    static let shared = ChatDiagnostics()
    enum Kind: String, Codable { case cloudWait, localOnly, network, conflict, service, response }
    struct Event: Codable {
        let requestId: UUID
        let kind: Kind
        let code: Int
        let timestamp: Int
    }
    private struct Batch: Encodable { let events: [Event] }
    private let defaults: UserDefaults
    private(set) var wake = UUID()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ api: DestinationAPI) -> String {
        "chat.diagnostics.\(api.accountID ?? 0).\(ChatDatabase.fingerprint(Data(api.baseURL.absoluteString.utf8)))"
    }

    func pending(_ api: DestinationAPI) -> [Event] {
        guard let data = defaults.data(forKey: key(api)),
              let events = try? JSONDecoder().decode([Event].self, from: data) else { return [] }
        return events.filter { $0.timestamp > Int(Date.now.timeIntervalSince1970) - 86400 }
    }

    func clear(_ api: DestinationAPI) { defaults.removeObject(forKey: key(api)) }

    func record(_ kind: Kind, api: DestinationAPI, code: Int = 0, id: UUID = UUID()) {
        guard api.accountID != nil, !Task.isCancelled else { return }
        let now = Int(Date.now.timeIntervalSince1970)
        var events = pending(api)
        guard !events.contains(where: { $0.kind == kind && $0.code == code && now - $0.timestamp < 30 }) else { return }
        ConsoleLogger().warning("map-chat \(kind.rawValue) code=\(code) request=\(id)", module: .network)
        events.append(Event(requestId: id, kind: kind, code: code, timestamp: now))
        defaults.set(try? JSONEncoder().encode(Array(events.suffix(20))), forKey: key(api))
        if events.count == 1 { wake = UUID() }
    }

    func flush(_ client: ChatAPI) async throws {
        let api = client.client
        let events = pending(api)
        guard !events.isEmpty, api.cloudAllowed(), !client.availability.localOnly else { return }
        let result: ChatAck = try await client.post("client-diagnostics/", body: Batch(events: events))
        guard result.ok else { throw DestinationAPIError.response }
        let sent = Set(events.map(\.requestId))
        let remaining = pending(api).filter { !sent.contains($0.requestId) }
        if remaining.isEmpty { clear(api) }
        else { defaults.set(try? JSONEncoder().encode(remaining), forKey: key(api)) }
    }

    func deliver(_ client: ChatAPI) async {
        var delay = 10
        while !Task.isCancelled && !pending(client.client).isEmpty {
            do { try await flush(client) }
            catch DestinationAPIError.http(400...499, let reason) where reason != "RATE_LIMITED" { return }
            catch { /* Retry on this foreground connection, or the next network wake. */ }
            if pending(client.client).isEmpty { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, 300)
        }
    }
}

extension ChatAPI {
    func teamRoute(_ id: String, planID: String) async throws -> HikingPublishedRoute {
        guard UUID(uuidString: planID) != nil, UUID(uuidString: id) != nil else { throw ChatFailure.stale }
        let route: HikingPublishedRoute = try await get("plan-live/\(planID)/route/\(id)/")
        guard route.teamOnly == true, route.id == route.versionId else { throw ChatFailure.stale }
        try await TrailTeamSession.validateRoute(route, versionID: id)
        try Task.checkCancellation()
        return route
    }
}
