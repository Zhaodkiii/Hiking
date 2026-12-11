import Foundation

extension DestinationAPI {
    func publicationActivity(_ id: UUID) async throws -> HikingCloudActivityRevision {
        guard let accountID else { throw DestinationAPIError.signIn }
        return try await HikingOSSBackend(baseURL: baseURL, accountID: accountID, tokens: tokens)
            .currentActivityRevision(activityID: id)
    }

    func ownedRoutes(cursor: String? = nil) async throws -> HikingPage<HikingOwnedRoute> {
        try await send("me/routes/", method: "GET", query: ["cursor": cursor],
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

    func publicationPreview(input: HikingRoutePublicationInput, destinationID: String,
                            activity: HikingCloudActivityRevision?,
                            published: HikingRoutePublicationDraft.Published?) async throws -> HikingRoutePublicationPreview {
        let request = PublicationPreviewRequest(
            destinationId: destinationID,
            title: input.title.trimmingCharacters(in: .whitespacesAndNewlines),
            description: input.description.trimmingCharacters(in: .whitespacesAndNewlines),
            difficulty: input.difficulty,
            routeType: input.routeType,
            coverage: input.coverage,
            estimatedDurationS: input.estimatedDurationMinutes.map { $0 * 60 },
            activityId: activity?.activityID,
            sourceRevision: activity?.serverRevision,
            gpx: activity == nil ? input.gpx : nil,
            includeGpxWaypoints: activity == nil ? input.includeGPXWaypoints : nil,
            trimStartM: input.trimStartM,
            trimEndM: input.trimEndM,
            waypointIds: input.waypointIDs.sorted { $0.uuidString < $1.uuidString },
            attachmentIds: input.attachmentIDs.sorted { $0.uuidString < $1.uuidString },
            routeId: published?.routeID,
            expectedVersionId: published?.versionID
        )
        return try await send("route-previews/", method: "POST", body: request,
                              authenticated: true, timeout: 60)
    }

    func publishRoute(_ submission: HikingRoutePublicationDraft.Submission) async throws -> HikingPublishedRoute {
        struct Request: Encodable { let previewId: UUID }
        return try await send("route-publications/", method: "POST",
                              body: Request(previewId: submission.previewID), authenticated: true,
                              key: submission.key.uuidString, timeout: 120)
    }

    func withdrawPublishedRoute(_ route: HikingRoutePublicationDraft.Published, key: UUID) async throws {
        struct Request: Encodable { let expectedVersionId: String }
        let _: PublicationEmpty = try await send(
            "routes/\(route.routeID)/withdraw/", method: "POST", body: Request(expectedVersionId: route.versionID),
            authenticated: true, key: key.uuidString, noContent: PublicationEmpty()
        )
    }
}

private struct PublicationEmpty: Codable {}

private struct PublicationPreviewRequest: Encodable {
    let destinationId: String
    let title: String
    let description: String
    let difficulty: String
    let routeType: String
    let coverage: String
    let estimatedDurationS: Int?
    let activityId: UUID?
    let sourceRevision: Int64?
    let gpx: String?
    let includeGpxWaypoints: Bool?
    let trimStartM: Int?
    let trimEndM: Int?
    let waypointIds: [UUID]
    let attachmentIds: [UUID]
    let routeId: String?
    let expectedVersionId: String?
}
