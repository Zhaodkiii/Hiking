import Foundation

nonisolated struct HikingActivitySyncAPIError: LocalizedError {
    let status: Int
    let businessCode: String?
    let currentRevision: Int?

    var errorDescription: String? {
        switch businessCode {
        case "REVISION_CONFLICT": "这次活动已在另一台设备更新。本机改动已保留。"
        case "FILE_NOT_READY": "活动文件尚未校验完成，请稍后重试。"
        default: "无法同步徒步活动（\(status)）。"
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

    func files(activityID: UUID) async throws -> [HikingOSSFile] {
        let response: Files<HikingOSSFile> = try await send(
            "activities/\(activityID.uuidString.lowercased())/files/", method: "GET", body: nil as Empty?
        )
        return response.files
    }

    func links(activityID: UUID, fileIDs: [UUID]) async throws -> [HikingOSSDownloadLink] {
        let response: Files<HikingOSSDownloadLink> = try await send(
            "file-links/", method: "POST", body: LinkRequest(activityID: activityID, fileIDs: fileIDs)
        )
        return response.files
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
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var (data, response) = try await perform(request)
        if response.statusCode == 401 {
            _ = try await authorizationForAccount()
            _ = try await tokens.forceRefreshTokens()
            (data, response) = try await perform(request)
        }
        let failure = try? JSONDecoder().decode(BackendError.self, from: data)
        if response.statusCode == 409, failure?.msg == "OBJECT_NOT_UPLOADED" {
            throw HikingOSSFileError.objectNotUploaded
        }
        if response.statusCode == 422, failure?.msg == "FILE_VERIFICATION_FAILED" {
            throw HikingOSSFileError.invalidStagingObject
        }
        guard (200..<300).contains(response.statusCode) else {
            if activitySync {
                let fields = try? JSONDecoder().decode(SyncErrorFields.self, from: data)
                throw HikingActivitySyncAPIError(status: response.statusCode, businessCode: failure?.msg,
                                                 currentRevision: fields?.data?.currentRevision)
            }
            throw HikingOSSFileError.apiStatus(response.statusCode)
        }
        let payload = try JSONDecoder().decode(BackendWrappedResponse<Value>.self, from: data)
        guard payload.code == 0 else { throw HikingOSSFileError.badResponse }
        return payload.data
    }

    private func authorizationForAccount() async throws -> String {
        let header = try await tokens.authorizationHeaderValue()
        guard let access = header.split(separator: " ").last,
              try JWTExpParser.parseClaims(String(access)).accountID == accountID else {
            throw HikingOSSFileError.accountChanged
        }
        return header
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var authorized = request
        authorized.setValue(try await authorizationForAccount(), forHTTPHeaderField: "Authorization")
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

    private struct Empty: Encodable {}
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
        var serverRevision: Int64? = nil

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

    func putShell(activityID: UUID, request: HikingActivityShellUpload, key: UUID) async throws -> HikingActivityRevisionReceipt {
        try await send(activityPath(activityID), method: "PUT", body: request, idempotencyKey: key, activitySync: true)
    }

    func putWaypoint(activityID: UUID, waypointID: UUID, request: HikingActivityWaypointUpload, key: UUID) async throws {
        let path = activityPath(activityID) + "waypoints/\(waypointID.uuidString.lowercased())/"
        let _: StagedReceipt = try await send(path, method: "PUT", body: request, idempotencyKey: key, activitySync: true)
    }

    func putAttachment(activityID: UUID, attachmentID: UUID, request: HikingActivityAttachmentUpload, key: UUID) async throws {
        let path = activityPath(activityID) + "attachments/\(attachmentID.uuidString.lowercased())/"
        let _: StagedReceipt = try await send(path, method: "PUT", body: request, idempotencyKey: key, activitySync: true)
    }

    func commit(activityID: UUID, request: HikingActivityRevisionUpload, key: UUID) async throws -> HikingActivityRevisionReceipt {
        try await send(activityPath(activityID) + "revisions/", method: "POST", body: request,
                       idempotencyKey: key, activitySync: true)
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

    private struct StagedReceipt: Decodable {}

    private struct Removal: Encodable {
        let baseRevision: Int

        enum CodingKeys: String, CodingKey { case baseRevision = "base_revision" }
    }
}
