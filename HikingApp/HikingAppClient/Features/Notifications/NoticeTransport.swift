import Foundation

/// Snake-case wire values are retained verbatim in the encrypted outbox.
/// Using String rather than floating point for versions preserves all 64 bits.
nonisolated enum NoticeValue: Codable, Sendable, Hashable, ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral {
    case string(String)
    case number(Int64)
    case flag(Bool)
    case list([NoticeValue])
    case object([String: NoticeValue])
    case null

    init(stringLiteral value: String) { self = .string(value) }
    init(dictionaryLiteral values: (String, NoticeValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: values))
    }
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let flag = try? value.decode(Bool.self) {
            self = .flag(flag)
        } else if let number = try? value.decode(Int64.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let list = try? value.decode([NoticeValue].self) {
            self = .list(list)
        } else {
            self = .object(try value.decode([String: NoticeValue].self))
        }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .string(let raw): try value.encode(raw)
        case .number(let raw): try value.encode(raw)
        case .flag(let raw): try value.encode(raw)
        case .list(let raw): try value.encode(raw)
        case .object(let raw): try value.encode(raw)
        }
    }
    var fields: [String: NoticeValue] {
        if case .object(let raw) = self { return raw }
        return [:]
    }
    subscript(key: String) -> NoticeValue {
        get { fields[key] ?? .null }
        set {
            var dict = fields
            dict[key] = newValue
            self = .object(dict)
        }
    }
    var text: String {
        switch self {
        case .number(let n): return String(n)
        case .string(let s): return s
        default: return ""
        }
    }
    var values: [NoticeValue] {
        if case .list(let array) = self { return array }
        return []
    }
    var integer: Int { Int(text) ?? 0 }
    func bool(_ fallback: Bool = false) -> Bool {
        if case .flag(let value) = self { return value }
        return fallback
    }
}

nonisolated struct NoticeFailure: Error {
    let status: Int
    let code: String
    var retryable: Bool { status == 429 || status >= 500 }
}

nonisolated struct NoticeCommand: Codable, Sendable, Identifiable {
    let id: String
    let path: String
    let method: String
    let body: NoticeValue?
    var revision: String?
    let expires: Date
    var eventRef: String
    var routeRef: String?
    private var created: Date? = .now
    var issuedAt: Date {
        get { created ?? .distantPast }
        set { created = newValue }
    }

    init(
        _ path: String, _ method: String = "GET", _ body: NoticeValue? = nil, revision: String? = nil,
        id: String = UUID().uuidString.lowercased(), expires: Date = .now.addingTimeInterval(86400),
        eventRef: String = ""
    ) {
        self.id = id
        self.path = path
        self.method = method
        self.body = body
        self.revision = revision
        self.expires = expires
        self.eventRef = eventRef
    }
}

@MainActor
struct NoticeTransport {
    let api: DestinationAPI
    let generation: UUID
    var exchange: (@MainActor (NoticeCommand) async throws -> NoticeValue)?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    func send(_ op: NoticeCommand) async throws -> NoticeValue {
        guard op.expires > Date(), !op.path.contains("..") else { throw NoticeFailure(status: 410, code: "EXPIRED") }
        if let exchange { return try await exchange(op) }
        let prefix = api.baseURL.appending(path: "api/v1/notifications/").absoluteString
        guard let url = URL(string: prefix + op.path) else { throw DestinationAPIError.response }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = op.method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if op.method != "GET" { request.setValue(op.id, forHTTPHeaderField: "Idempotency-Key") }
        if let revision = op.revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match") }
        if let body = op.body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let authenticated = op.path != "endpoints/revoke/"
        for attempt in 0...1 {
            if authenticated {
                request.setValue(try await api.authorization(generation), forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await Self.session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw DestinationAPIError.response }
            if authenticated {
                guard generation == (await api.tokens.sessionGeneration()) else { throw CancellationError() }
                if http.statusCode == 401 {
                    try await api.tokens.handleUnauthorized(
                        data: data, generation: generation,
                        header: request.value(forHTTPHeaderField: "Authorization"), canRetry: attempt == 0)
                    if attempt == 0 { continue }
                }
            }
            let envelope = try? JSONDecoder().decode(NoticeValue.self, from: data)
            guard (200...299).contains(http.statusCode) else {
                throw NoticeFailure(status: http.statusCode, code: envelope?["error"]["code"].text ?? "")
            }
            guard let value = envelope?["data"], case .object = value else { throw DestinationAPIError.response }
            return value
        }
        throw DestinationAPIError.signIn
    }
}

nonisolated struct ServiceNotice: Identifiable, Equatable, Hashable, Sendable {
    let id, group, scene, title, summary, route: String
    let date: Date
    let read: Bool
    init?(_ value: NoticeValue) {
        id = value["id"].text
        guard UUID(uuidString: id) != nil, let date = try? ChatWire.date(value["sort_at"].text) else { return nil }
        self.date = date
        group = value["group"].text
        scene = value["scene"].text
        title = value["title"].text
        summary = value["summary"].text
        route = value["route_ref"].text
        read = value["read"].bool()
    }
}
