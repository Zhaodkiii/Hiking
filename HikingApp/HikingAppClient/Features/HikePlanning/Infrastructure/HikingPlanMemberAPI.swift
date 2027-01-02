import Foundation

private struct HikingPlanMemberNoContent: Codable {}

extension DestinationAPI {
    func planApplication(_ planID: String) async throws -> HikingPlanApplication {
        try await send("plans/\(planID)/my-application/", method: "GET",
                       body: nil as HikingPlanMemberNoContent?, authenticated: true)
    }

    func planApplications(_ planID: String, status: String, cursor: String?) async throws -> HikingPage<HikingPlanApplication> {
        try await send("plans/\(planID)/applications/", method: "GET", query: ["status": status, "cursor": cursor],
                       body: nil as HikingPlanMemberNoContent?, authenticated: true)
    }

    func applyForPlan(_ planID: String, itineraryRevision: Int, note: String, key: String) async throws {
        struct Body: Encodable { let itineraryRevision: Int; let note: String; let rulesAccepted = true }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/applications/", method: "POST",
            body: Body(itineraryRevision: itineraryRevision, note: note), authenticated: true,
            key: key, noContent: HikingPlanMemberNoContent()
        )
        PlazaCalendar.shared.invalidate()
        await planSnapshot([]).clear()
    }

    func decidePlanApplication(_ planID: String, applicationID: String, decision: String,
                               revision: Int, reason: String?, key: String) async throws {
        struct Body: Encodable { let revision: Int; let decision: String; let reason: String? }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/applications/\(applicationID)/decision/", method: "POST",
            body: Body(revision: revision, decision: decision, reason: reason), authenticated: true,
            key: key, noContent: HikingPlanMemberNoContent()
        )
        PlazaCalendar.shared.invalidate()
        await planSnapshot([]).clear()
    }

    func changePlanApplication(_ planID: String, action: String, itineraryRevision: Int,
                               decision: String? = nil, keepSolo: Bool? = nil, key: String) async throws {
        struct Body: Encodable { let itineraryRevision: Int?; let decision: String?; let rulesAccepted: Bool?; let keepSolo: Bool? }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/my-application/\(action)/", method: "POST",
            body: Body(itineraryRevision: action == "withdraw" ? nil : itineraryRevision, decision: decision,
                       rulesAccepted: action == "refresh" ? true : nil, keepSolo: keepSolo), authenticated: true,
            key: key, noContent: HikingPlanMemberNoContent()
        )
        PlazaCalendar.shared.invalidate()
        await planSnapshot([]).clear()
    }

    func changePlanState(_ planID: String, action: String, revision: Int, reason: String?, key: String) async throws {
        struct Body: Encodable { let revision: Int; let reason: String? }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/\(action)/", method: "POST", body: Body(revision: revision, reason: reason),
            authenticated: true, key: key, noContent: HikingPlanMemberNoContent()
        )
        await planSnapshot([]).clear()
        NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
    }

    func removePlanParticipant(_ planID: String, applicationID: String,
                               revision: Int, reason: String, key: String) async throws {
        struct Body: Encodable { let revision: Int; let reason: String }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/participants/\(applicationID)/remove/", method: "POST",
            body: Body(revision: revision, reason: reason), authenticated: true,
            key: key, noContent: HikingPlanMemberNoContent()
        )
        PlazaCalendar.shared.invalidate()
        await planSnapshot([]).clear()
    }

    func planBriefing(_ planID: String) async throws -> HikingPlanMemberBriefing {
        try await send("plans/\(planID)/briefing/", method: "GET",
                       body: nil as HikingPlanMemberNoContent?, authenticated: true)
    }

    func createPlanAnnouncement(_ planID: String, body text: String, key: String) async throws {
        struct Body: Encodable { let body: String }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/announcements/", method: "POST", body: Body(body: text),
            authenticated: true, key: key, noContent: HikingPlanMemberNoContent()
        )
    }

    func createPlanInvite(_ planID: String, expiresAt: Date, key: String) async throws -> HikingPlanInvite {
        struct Body: Encodable { let expiresAt: String }
        return try await send("plans/\(planID)/invites/", method: "POST",
                              body: Body(expiresAt: expiresAt.ISO8601Format()), authenticated: true, key: key)
    }

    func revokePlanInvite(_ planID: String, id: String, key: String) async throws {
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/invites/\(id)/", method: "DELETE", body: HikingPlanMemberNoContent(),
            authenticated: true, key: key, noContent: HikingPlanMemberNoContent()
        )
    }

    func submitPlanReport(_ planID: String, category: String, detail: String, key: String) async throws {
        struct Body: Encodable { let category: String; let detail: String }
        let _: HikingPlanMemberNoContent = try await send(
            "plans/\(planID)/reports/", method: "POST", body: Body(category: category, detail: detail),
            authenticated: true, key: key, noContent: HikingPlanMemberNoContent()
        )
    }

    func blockPlanOrganizer(_ accountID: Int64, key: String) async throws {
        struct Body: Encodable { let userId: String }
        let _: HikingPlanMemberNoContent = try await send(
            "me/blocks/", method: "POST", body: Body(userId: String(accountID)), authenticated: true,
            key: key, noContent: HikingPlanMemberNoContent()
        )
        PlazaCalendar.shared.invalidate()
        await planSnapshot([]).clear()
    }

    func planNotices(cursor: String?) async throws -> HikingPage<HikingPlanNotice> {
        try await send("me/plan-notifications/", method: "GET", query: ["cursor": cursor],
                       body: nil as HikingPlanMemberNoContent?, authenticated: true)
    }

    func readPlanNotice(_ id: String, key: String) async throws {
        let _: HikingPlanMemberNoContent = try await send(
            "me/plan-notifications/\(id)/read/", method: "POST", body: HikingPlanMemberNoContent(),
            authenticated: true, key: key, noContent: HikingPlanMemberNoContent()
        )
    }
}

extension DestinationAPI {
    func planInvites(_ planID: String, cursor: String? = nil) async throws -> HikingPage<HikingPlanInviteSummary> {
        try await send("plans/\(planID)/invites/", method: "GET", query: ["cursor": cursor],
                       body: nil as HikingPlanMemberNoContent?, authenticated: true)
    }
}
