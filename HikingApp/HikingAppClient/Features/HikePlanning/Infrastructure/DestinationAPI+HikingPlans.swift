import Foundation

extension Notification.Name {
    static let createdTeamsChanged = Notification.Name("hiking.createdTeamsChanged")
}

extension DestinationAPI {
    func createdTeams() async throws -> [HikingPlan] {
        var cursor: String?
        var teams = [HikingPlan]()
        repeat {
            try Task.checkCancellation()
            let page: HikingPage<HikingPlan> = try await send(
                "me/plans/", method: "GET",
                query: ["scope": "created_teams", "view": "home", "cursor": cursor, "limit": "50"],
                body: nil as HikingPlanEmpty?, authenticated: true)
            teams.append(contentsOf: page.items)
            cursor = page.nextCursor
        } while cursor != nil
        return teams
    }

    func plans(_ filters: HikingPlanFilters = .init(), cursor: String? = nil, limit: Int? = nil,
               onCache: ((Date?) -> Void)? = nil) async throws -> HikingPage<HikingPlan> {
        try await send(
            "plans/", method: "GET",
            query: [
                "destination_id": filters.destinationId, "route_id": filters.routeId, "region": filters.region,
                "from": filters.from.map(HikingPlanDate.string), "to": filters.until.map(HikingPlanDate.string),
                "difficulty": filters.difficulty, "seats_available": filters.seatsAvailable ? "true" : nil,
                "cursor": cursor, "limit": limit.map(String.init),
            ],
            body: nil as HikingPlanEmpty?, onCache: onCache
        )
    }

    func homePlans() async throws -> HikingHomePlanSummary {
        try await send("me/plans/", method: "GET", query: ["view": "home", "scope": "all", "limit": "12"],
                       body: nil as HikingPlanEmpty?, authenticated: true)
    }

    func plan(_ id: String) async throws -> HikingPlan {
        let plan: HikingPlan = try await send("plans/\(id)/", method: "GET",
                                               body: nil as HikingPlanEmpty?, authenticated: accountID != nil)
        guard plan.id.caseInsensitiveCompare(id) == .orderedSame else { throw DestinationAPIError.response }
        return plan
    }

    func myPlans(scope: String, cursor: String? = nil) async throws -> HikingPage<HikingPlan> {
        try await send("me/plans/", method: "GET", query: ["scope": scope, "cursor": cursor],
                       body: nil as HikingPlanEmpty?, authenticated: true)
    }

    func planningRoutes(destinationID: String, cursor: String? = nil) async throws -> HikingPage<HikingPublishedRoute> {
        try await send("destinations/\(destinationID)/routes/", method: "GET",
                       query: ["purpose": "planning", "cursor": cursor], body: nil as HikingPlanEmpty?)
    }

    func createPlan(_ request: HikingPlanEditRequest, key: UUID) async throws -> HikingPlan {
        let created: HikingPlan = try await send("plans/", method: "POST", body: request, authenticated: true, key: key.uuidString)
        await planSnapshot([]).clear()
        return created
    }

    func updatePlan(_ id: String, request: HikingPlanEditRequest, key: UUID) async throws -> HikingPlan {
        let updated: HikingPlan = try await send("plans/\(id)/", method: "PATCH", body: request, authenticated: true, key: key.uuidString)
        await planSnapshot([]).clear()
        NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
        return updated
    }

    func publishPlan(_ id: String, revision: Int, visibility: String, key: UUID) async throws -> HikingPlan {
        struct PublishRequest: Encodable { let revision: Int; let visibility: String }
        let published: HikingPlan = try await send("plans/\(id)/publish/", method: "POST",
                              body: PublishRequest(revision: revision, visibility: visibility),
                              authenticated: true, key: key.uuidString)
        await planSnapshot([]).clear()
        NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
        return published
    }
}

private struct HikingPlanEmpty: Encodable {}
