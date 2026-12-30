import Foundation

nonisolated struct HikingActivitySyncAPIError: LocalizedError {
    let status: Int
    let businessCode: String?
    let currentRevision: Int?

    var errorDescription: String? {
        switch businessCode {
        case "REVISION_CONFLICT": L10n.ui("这次活动已在另一台设备更新。本机改动已保留。")
        case "FILE_NOT_READY": L10n.ui("活动文件尚未上传完成，请稍后重试。")
        default: status == 401 ? L10n.ui("请登录原账号继续同步。") : L10n.ui("暂时无法同步徒步活动，本机记录已保留。")
        }
    }
}

/// Metadata requests use the current app token, pinned to the account that started the transfer.
@MainActor
struct HikingOSSBackend: HikingOSSFileAPI {
    let baseURL: URL
    let accountID: Int64
    let tokens: AuthTokenProvider
    private let session = HikingOSSFiles.makeTransferSession()

    func start(_ request: HikingOSSUploadRequest) async throws -> HikingOSSUpload {
        try await send("uploads/", method: "POST", body: request)
    }

    func complete(_ uploadID: UUID) async throws -> HikingOSSUpload {
        try await send("uploads/\(uploadID.uuidString.lowercased())/complete/", method: "POST", body: Empty())
    }

    private func send<Body: Encodable, Value: Decodable>(
        _ path: String, method: String, body: Body?, query: [URLQueryItem] = [],
        idempotencyKey: UUID? = nil, activitySync: Bool = false
    ) async throws -> Value {
        let endpoint = baseURL.appending(path: "api/v1/hiking/\(path)")
        let url = query.isEmpty ? endpoint : endpoint.appending(queryItems: query)
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let idempotencyKey {
            request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        }
        if let body {
            if let batch = body as? CrewUpload {
                request.httpBody = try await Task.detached(priority: .utility) { try JSONEncoder().encode(batch) }.value
            } else {
                request.httpBody = try JSONEncoder().encode(body)
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let generation = await tokens.sessionGeneration()
        let header = try await authorizationForAccount(generation)
        var (data, response) = try await perform(request, header: header)
        if response.statusCode == 401 {
            try await tokens.handleUnauthorized(data: data, generation: generation, header: header, canRetry: true)
            (data, response) = try await perform(request, header: authorizationForAccount(generation))
            if response.statusCode == 401 {
                try await tokens.handleUnauthorized(data: data, generation: generation, header: nil, canRetry: false)
            }
        }
        guard await tokens.sessionGeneration() == generation else { throw HikingOSSFileError.accountChanged }
        try HikingOSSFiles.checkRetryAfter(response)
        guard (200..<300).contains(response.statusCode) else {
            let failure = try? JSONDecoder().decode(BackendError.self, from: data)
            if activitySync {
                let fields = try? JSONDecoder().decode(SyncErrorFields.self, from: data)
                throw HikingActivitySyncAPIError(status: response.statusCode, businessCode: failure?.msg,
                                                 currentRevision: fields?.data?.currentRevision)
            }
            throw HikingOSSFileError.apiStatus(response.statusCode)
        }
        if Value.self == CrewPage.self {
            let page = try await CrewPage.decode(data)
            guard let value = page as? Value else { throw HikingOSSFileError.badResponse }
            return value
        }
        let payload = try JSONDecoder().decode(BackendWrappedResponse<Value>.self, from: data)
        guard payload.code == 0 else { throw HikingOSSFileError.badResponse }
        return payload.data
    }

    private func authorizationForAccount(_ generation: UUID) async throws -> String {
        let header = try await tokens.authorizationHeaderValue(for: generation)
        guard let access = header.split(separator: " ").last,
              try JWTExpParser.parseClaims(String(access)).accountID == accountID else {
            throw HikingOSSFileError.accountChanged
        }
        return header
    }

    private func perform(_ request: URLRequest, header: String) async throws -> (Data, HTTPURLResponse) {
        var authorized = request
        authorized.setValue(header, forHTTPHeaderField: "Authorization")
        try Task.checkCancellation()
        // Signed links appear in the JSON response. Keep this request out of verbose payload logs.
        do {
            let (data, result) = try await session.data(for: authorized)
            guard let response = result as? HTTPURLResponse else { throw HikingOSSFileError.badResponse }
            return (data, response)
        } catch is URLError {
            throw HikingOSSFileError.connectionInterrupted
        }
    }

    private struct Empty: Codable {}
    private struct Files<File: Decodable>: Decodable { let files: [File] }
    private struct SyncErrorFields: Decodable {
        let data: Details?

        struct Details: Decodable {
            let currentRevision: Int?

            enum CodingKeys: String, CodingKey { case currentRevision = "current_revision" }
        }
    }
    private struct LinkRequest: Encodable {
        let activityID: UUID
        let fileIDs: [UUID]
        let serverRevision: Int64

        enum CodingKeys: String, CodingKey {
            case activityID = "activity_id"
            case fileIDs = "file_ids"
            case serverRevision = "server_revision"
        }
    }
}

extension HikingOSSBackend: HikingActivityWriteAPI, HikingCloudRestoreAPI {
    private func activityPath(_ activityID: UUID) -> String {
        "activities/\(activityID.uuidString.lowercased())/"
    }

    func commitSnapshot(activityID: UUID, request: HikingSnapshotRequest) async throws -> HikingSnapshotReceipt {
        let path = activityPath(activityID) + "snapshots/\(request.revision.snapshot_id.uuidString.lowercased())/"
        return try await send(path, method: "PUT", body: request, activitySync: true)
    }

    func delete(activityID: UUID, baseRevision: Int, key: UUID) async throws -> HikingActivityRevisionReceipt {
        try await send(activityPath(activityID), method: "DELETE", body: Removal(baseRevision: baseRevision),
                       idempotencyKey: key, activitySync: true)
    }

    func activityPage(snapshotCursor: Int64?, pageToken: String?) async throws -> HikingCloudActivityPage {
        var query: [URLQueryItem] = []
        if let snapshotCursor { query.append(URLQueryItem(name: "snapshot_cursor", value: String(snapshotCursor))) }
        if let pageToken { query.append(URLQueryItem(name: "page_token", value: pageToken)) }
        return try await send("activities/", method: "GET", body: nil as Empty?, query: query, activitySync: true)
    }

    func activityChanges(cursor: Int64) async throws -> HikingCloudActivityChanges {
        try await send("changes/", method: "GET", body: nil as Empty?,
                       query: [URLQueryItem(name: "cursor", value: String(cursor))], activitySync: true)
    }

    func currentActivityRevision(activityID: UUID) async throws -> HikingCloudActivityRevision {
        try await send(activityPath(activityID), method: "GET", body: nil as Empty?, activitySync: true)
    }

    func activityRevision(activityID: UUID, revision: Int64) async throws -> HikingCloudActivityRevision {
        try await send(activityPath(activityID) + "revisions/\(revision)/", method: "GET", body: nil as Empty?, activitySync: true)
    }

    func revisionFileLinks(activityID: UUID, revision: Int64, fileIDs: [UUID]) async throws -> [HikingOSSDownloadLink] {
        var links: [HikingOSSDownloadLink] = []
        for offset in stride(from: 0, to: fileIDs.count, by: 50) {
            let batch = Array(fileIDs[offset ..< min(offset + 50, fileIDs.count)])
            let response: Files<HikingOSSDownloadLink> = try await send(
                "file-links/", method: "POST", body: LinkRequest(activityID: activityID, fileIDs: batch, serverRevision: revision),
                activitySync: true
            )
            links.append(contentsOf: response.files)
        }
        return links
    }


    private struct Removal: Encodable {
        let baseRevision: Int

        enum CodingKeys: String, CodingKey { case baseRevision = "base_revision" }
    }
}

extension HikingOSSBackend {
    func liveGet<T: Decodable>(_ session: UUID, suffix: String = "") async throws -> T {
        try await send("live/\(session.uuidString.lowercased())/\(suffix)", method: "GET", body: Optional<Empty>.none)
    }

    func livePost<T: Decodable>(_ activity: UUID, body: LiveUpdate) async throws -> T {
        try await send(activityPath(activity) + "live/", method: "POST", body: body)
    }

    func endLive(_ activity: UUID, scope: String = "all") async throws {
        let _: Empty = try await send(activityPath(activity) + "live/", method: "DELETE", body: Optional<Empty>.none,
                                      query: [URLQueryItem(name: "scope", value: scope)])
    }
}

extension HikingOSSBackend {
    func crew<T: Decodable>(_ id: UUID, method: String = "GET", body: CrewUpload? = nil,
                            known: String = "", suffix: String = "") async throws -> T {
        try await send(activityPath(id) + "crew/" + suffix, method: method, body: body,
                       query: known.isEmpty ? [] : [URLQueryItem(name: "known", value: known)])
    }
}
