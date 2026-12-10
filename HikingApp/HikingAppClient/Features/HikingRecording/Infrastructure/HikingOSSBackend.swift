import Foundation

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
        _ path: String, method: String, body: Body?
    ) async throws -> Value {
        var request = URLRequest(url: baseURL.appending(path: "api/v1/hiking/\(path)"), timeoutInterval: 15)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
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
        let failure = (try? JSONDecoder().decode(BackendError.self, from: data))?.msg
        if response.statusCode == 409, failure == "OBJECT_NOT_UPLOADED" {
            throw HikingOSSFileError.objectNotUploaded
        }
        if response.statusCode == 422, failure == "FILE_VERIFICATION_FAILED" {
            throw HikingOSSFileError.invalidStagingObject
        }
        guard (200..<300).contains(response.statusCode) else {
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
    private struct LinkRequest: Encodable {
        let activityID: UUID
        let fileIDs: [UUID]

        enum CodingKeys: String, CodingKey {
            case activityID = "activity_id"
            case fileIDs = "file_ids"
        }
    }
}
