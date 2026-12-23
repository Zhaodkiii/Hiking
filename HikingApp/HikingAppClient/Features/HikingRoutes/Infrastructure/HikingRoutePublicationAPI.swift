import Foundation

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

    private func uploadGPX(_ source: GPXUploadSource) async throws -> String {
        struct Manifest: Encodable { let sizeBytes: Int; let sha256: String }
        struct Ticket: Decodable { let url: URL; let token: String; let headers: [String: String] }
        let signed: Ticket = try await send(
            "route-gpx-uploads/", method: "POST", body: Manifest(sizeBytes: source.bytes.count, sha256: source.digest),
            authenticated: true
        )
        let request = try HikingDirectUpload.request(url: signed.url, headers: signed.headers,
            mime: "application/gpx+xml", size: source.bytes.count)
        try await HikingDirectUpload.put(request, bytes: source.bytes)
        return signed.token
    }

    func publicationPreview(input: HikingRoutePublicationInput, destinationID: String,
                            activity: HikingCloudActivityRevision?,
                            published: HikingRoutePublicationDraft.Published?, replacing: UUID? = nil) async throws -> HikingRoutePublicationPreview {
        guard let accountID else { throw DestinationAPIError.signIn }
        let source = try await GPXUploadSource.prepare(activity == nil ? input.gpx : nil)
        var request = PublicationPreviewRequest(
            replacesPreviewId: replacing, destinationId: destinationID,
            title: input.title.trimmingCharacters(in: .whitespacesAndNewlines),
            description: input.description.trimmingCharacters(in: .whitespacesAndNewlines),
            difficulty: input.difficulty,
            routeType: input.routeType,
            coverage: input.coverage,
            estimatedDurationS: input.estimatedDurationMinutes.map { $0 * 60 },
            activityId: activity?.activityID,
            sourceRevision: activity?.serverRevision,
            gpxToken: nil,
            includeGpxWaypoints: activity == nil ? input.includeGPXWaypoints : nil,
            trimStartM: input.trimStartM,
            trimEndM: input.trimEndM,
            confirmedUnlocatedPhotoIds: input.confirmedUnlocatedPhotoIds,
            routeId: published?.routeID,
            expectedVersionId: published?.versionID
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let attempt = try RoutePreviewAttempt(server: baseURL, owner: accountID, manifest: encoder.encode(request),
                                              sourceDigest: source?.digest ?? "")
        typealias Response = RouteFileOperation<HikingRoutePublicationPreview>
        do {
            var reply: Response?
            if attempt.resumed {
                do {
                    let prior: Response = try await send("route-previews/operations/by-key/", method: "GET",
                        body: nil as PublicationEmpty?, authenticated: true, key: attempt.key)
                    reply = prior
                } catch DestinationAPIError.http(404, _) {
                    // No accepted operation. Obtain a new one-shot staging grant.
                }
            }
            if reply == nil {
                if let source { request.gpxToken = try await uploadGPX(source) }
                try Task.checkCancellation()
                let accepted: Response = try await send("route-previews/", method: "POST", body: request,
                    authenticated: true, key: attempt.key, timeout: 20)
                reply = accepted
            }
            guard let reply else { throw DestinationAPIError.response }
            let preview = try await waitForRoute(reply, at: "route-previews/")
            attempt.finish()
            return preview
        } catch DestinationAPIError.http(let status, let reason) {
            if [400, 404, 409, 410, 413, 422].contains(status) { attempt.finish() }
            throw DestinationAPIError.http(status, reason)
        }
    }

    func publishGPX(_ submission: HikingRoutePublicationDraft.Submission) async throws -> HikingPublishedRoute {
        struct Request: Encodable { let previewId: UUID }
        let reply: RouteFileOperation<HikingPublishedRoute> = try await send("route-publications/", method: "POST",
            body: Request(previewId: submission.previewID), authenticated: true, key: submission.key.uuidString, timeout: 20)
        let route = try await waitForRoute(reply, at: "route-publications/")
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
    var gpxToken: String?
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
