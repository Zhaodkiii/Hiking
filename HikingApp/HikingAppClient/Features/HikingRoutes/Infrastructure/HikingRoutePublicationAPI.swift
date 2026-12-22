import Foundation
import CryptoKit

extension DestinationAPI {
    func publicationActivity(_ id: UUID) async throws -> HikingCloudActivityRevision {
        guard let accountID else { throw DestinationAPIError.signIn }
        return try await HikingOSSBackend(baseURL: baseURL, accountID: accountID, tokens: tokens)
            .currentActivityRevision(activityID: id)
    }

    func ownedRoutes(cursor: String? = nil, activity: String? = nil, route: String? = nil) async throws -> HikingPage<HikingOwnedRoute> {
        try await send("me/routes/", method: "GET", query: ["cursor": cursor, "activity_id":activity, "route_id":route],
                       body: nil as PublicationEmpty?, authenticated: true)
    }

    func savedPublicationPreviews(cursor: String? = nil) async throws -> HikingPage<HikingRoutePublicationPreview> {
        try await send("route-previews/", method: "GET", query: ["cursor": cursor],
                       body: nil as PublicationEmpty?, authenticated: true)
    }

    func publicationPreview(id: UUID) async throws -> HikingRoutePublicationPreview {
        try await send("route-previews/\(id.uuidString.lowercased())/", method: "GET",
                       body: nil as PublicationEmpty?, authenticated: true)
    }

    func publicationActivity(_ id: UUID, revision: Int64) async throws -> HikingCloudActivityRevision {
        guard let accountID else { throw DestinationAPIError.signIn }
        return try await HikingOSSBackend(baseURL: baseURL, accountID: accountID, tokens: tokens)
            .activityRevision(activityID: id, revision: revision)
    }

    private func uploadGPX(_ text: String) async throws -> String {
        struct Manifest: Encodable { let sizeBytes: Int; let sha256: String }
        struct Ticket: Decodable { let url: URL; let token: String; let headers: [String: String] }
        let bytes = Data(text.utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let signed: Ticket = try await send(
            "route-gpx-uploads/", method: "POST", body: Manifest(sizeBytes: bytes.count, sha256: digest),
            authenticated: true
        )
        var put = try HikingOSSFiles.signedRequest(signed.url, method: "PUT")
        let allowed = ["content-type", "content-length", "x-oss-object-acl", "x-oss-forbid-overwrite"]
        for (key, value) in signed.headers {
            guard allowed.contains(key.lowercased()) else { throw HikingOSSFileError.badResponse }
            put.setValue(value, forHTTPHeaderField: key)
        }
        let session = HikingOSSFiles.makeTransferSession()
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.upload(for: put, from: bytes)
        try HikingOSSFiles.check(response)
        return signed.token
    }

    func publicationPreview(input: HikingRoutePublicationInput, destinationID: String,
                            activity: HikingCloudActivityRevision?,
                            published: HikingRoutePublicationDraft.Published?, replacing: UUID? = nil, allowInline: Bool = false) async throws -> HikingRoutePublicationPreview {
        var inline: String?
        var gpxToken: String?
        if activity == nil, let text = input.gpx {
            if allowInline && input.includeGPXWaypoints == false && text.utf8.count <= 1_048_576 {
                inline = text
            } else {
                gpxToken = try await uploadGPX(text)
            }
        }
        let request = PublicationPreviewRequest(
            replacesPreviewId: replacing, destinationId: destinationID,
            title: input.title.trimmingCharacters(in: .whitespacesAndNewlines),
            description: input.description.trimmingCharacters(in: .whitespacesAndNewlines),
            difficulty: input.difficulty,
            routeType: input.routeType,
            coverage: input.coverage,
            estimatedDurationS: input.estimatedDurationMinutes.map { $0 * 60 },
            activityId: activity?.activityID,
            sourceRevision: activity?.serverRevision,
            gpxToken: gpxToken, inlineGpx: inline,
            includeGpxWaypoints: activity == nil ? input.includeGPXWaypoints : nil,
            trimStartM: input.trimStartM,
            trimEndM: input.trimEndM,
            confirmedUnlocatedPhotoIds: input.confirmedUnlocatedPhotoIds,
            routeId: published?.routeID,
            expectedVersionId: published?.versionID
        )
        return try await send("route-previews/", method: "POST", body: request,
                              authenticated: true, timeout: 60)
    }

    func publishGPX(_ submission: HikingRoutePublicationDraft.Submission) async throws -> HikingPublishedRoute {
        struct Request: Encodable { let previewId: UUID }
        let route: HikingPublishedRoute = try await send("route-publications/", method: "POST",
                              body: Request(previewId: submission.previewID), authenticated: true,
                              key: submission.key.uuidString, timeout: 120)
        await HikingCatalogSync.shared.published()
        return route
    }

    func withdrawPublishedRoute(_ route: HikingRoutePublicationDraft.Published, key: UUID) async throws {
        struct Request: Encodable { let expectedVersionId: String }
        let _: PublicationEmpty = try await send(
            "routes/\(route.routeID)/withdraw/", method: "POST", body: Request(expectedVersionId: route.versionID),
            authenticated: true, key: key.uuidString, noContent: PublicationEmpty()
        )
        if let id = UUID(uuidString: route.routeID) {
            await HikingCatalogSync.shared.withdrawn(id, server: baseURL)
        }
    }
}

private struct PublicationEmpty: Codable {}

private struct PublicationPreviewRequest: Encodable {
    let replacesPreviewId: UUID?
    let destinationId: String
    let title: String
    let description: String
    let difficulty: String
    let routeType: String
    let coverage: String
    let estimatedDurationS: Int?
    let activityId: UUID?
    let sourceRevision: Int64?
    let gpxToken: String?
    let inlineGpx: String?
    let includeGpxWaypoints: Bool?
    let trimStartM: Int?
    let trimEndM: Int?
    let confirmedUnlocatedPhotoIds: [String]?
    let routeId: String?
    let expectedVersionId: String?
}

extension DestinationAPI {
    func createPublication(snapshot: HikingPendingPublicationRequest, key: UUID) async throws -> HikingPublicationJob {
        try await send("route-publications/", method: "POST", body: snapshot,
                       authenticated: true, key: key.uuidString, timeout: 20)
    }

    func createPublication(previewID: UUID, key: UUID) async throws -> HikingPublicationJob {
        struct Request: Encodable { let previewId: UUID }
        return try await send("route-publications/", method: "POST", body: Request(previewId: previewID),
                              authenticated: true, key: key.uuidString, timeout: 20)
    }

    func publicationJob(id: UUID?, key: UUID) async throws -> HikingPublicationJob {
        let suffix = id?.uuidString.lowercased() ?? "by-key"
        return try await send("route-publications/\(suffix)/", method: "GET", body: nil as PublicationEmpty?,
                              authenticated: true, key: key.uuidString)
    }

    func activePublications(activity: UUID? = nil, cursor: String? = nil) async throws -> HikingPage<HikingPublicationJob> {
        try await send("route-publications/", method: "GET",
                       query: ["active": "1", "activity_id": activity?.uuidString, "cursor": cursor],
                       body: nil as PublicationEmpty?, authenticated: true)
    }

    func cancelPublication(id: UUID?, key: UUID) async throws {
        let suffix = id.map { "\($0.uuidString.lowercased())/cancel" } ?? "cancel-by-key"
        let _: PublicationEmpty = try await send("route-publications/\(suffix)/", method: "POST", body: PublicationEmpty(),
                                                   authenticated: true, key: key.uuidString, noContent: PublicationEmpty())
    }
}
