import Foundation

struct HikingPlanMember: Codable {
    let id: Int64
    let displayName: String
}

struct HikingPlanApplication: Decodable, Identifiable {
    var id: String { applicationId }
    let applicationId: String
    let planId: String
    let user: HikingPlanMember?
    let status: String
    let note: String?
    let itineraryRevision: Int
    let reconfirmDueAt: String?
    let seatsRemaining: Int?
    let allowedActions: [String]?
    let revision: Int?
}

struct HikingPlanMemberBriefing: Codable {
    let planId: String
    let revision: Int
    let itineraryRevision: Int
    let meetAt: String?
    let startsAt: String?
    let timezone: String?
    let meeting: HikingPlanMeeting?
    let equipment: String?
    let requirements: String?
    let transportNote: String?
    let routeVersionId: String?
    let routeId: String?
    let routeTitle: String?
    let routePreviewLines: [[[Double]]]?
    let destinationName: String?
    let announcements: [HikingPlanAnnouncement]?
    let changeReason: String?
    let updatedAt: String?
    let serverTime: String?
    let routeAvailable: Bool
    let hasRoute: Bool
    let lifecycle: String?
    let publicDiff: PublicDiff?
    let restrictedDiff: RestrictedDiff?

    struct Change<Value: Codable>: Codable {
        let from: Value?
        let to: Value?
    }

    struct PublicDiff: Codable {
        let meetAt: Change<String>?
        let startsAt: Change<String>?
        let endsEta: Change<String>?
        let routeVersionId: Change<String>?
    }

    struct RestrictedDiff: Codable {
        let meeting: Change<HikingPlanMeeting>?
    }
}

struct HikingPlanAnnouncement: Codable, Identifiable {
    let id: String
    let body: String
    let createdAt: String
}

struct HikingPlanNotice: Decodable, Identifiable {
    let id: String
    let planId: String?
    let kind: String
    let title: String
    let message: String
    let createdAt: String
    let readAt: String?
    let deepLink: String?
}

struct HikingPlanInvite: Decodable {
    let id: String
    let token: String
    let expiresAt: String
    let deepLink: URL
}

enum HikingPlanMemberLabels {
    static func participation(_ code: String) -> String {
        switch code {
        case "pending": L10n.ui("待审核")
        case "accepted": L10n.ui("已加入")
        case "reconfirm": L10n.ui("待重新确认")
        case "rejected": L10n.ui("未通过")
        case "withdrawn": L10n.ui("已退出")
        case "removed": L10n.ui("已移出")
        case "expired": L10n.ui("已失效")
        default: L10n.ui("报名状态已更新")
        }
    }

    static func date(_ value: String?) -> Date? { value.flatMap(HikingPlanDate.parse) }

    static func schedule(_ date: Date?, in zone: String?) -> String {
        guard let date else { return L10n.ui("待定") }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        if let zone, let timeZone = TimeZone(identifier: zone) {
            style.timeZone = timeZone
        }
        return date.formatted(style)
    }

    static func message(_ error: Error) -> String {
        guard case let DestinationAPIError.http(_, code) = error else { return error.localizedDescription }
        switch code {
        case "SOLD_OUT", "PLAN_FULL": return L10n.ui("名额已满，返回详情可查看最新状态。")
        case "SIGNUP_CLOSED", "SIGNUP_NOT_OPEN": return L10n.ui("报名已停止，请查看最新安排。")
        case "ITINERARY_CHANGED", "REVISION_CONFLICT": return L10n.ui("行程已更新，请核对新安排后重试。")
        case "NOT_ENOUGH_PARTICIPANTS": return L10n.ui("已确认人数还未达到成行要求。")
        case "MEETING_POINT_REQUIRED": return L10n.ui("请先在编辑计划中设置精确集合点。")
        case "ROUTE_VERSION_UNAVAILABLE": return L10n.ui("当前线路版本已不可用，请联系发起人更新行程。")
        case "INVITE_EXPIRED": return L10n.ui("邀请已失效，请发起人重新生成。")
        case "FORMAL_ACCOUNT_REQUIRED": return L10n.ui("请使用正式账号登录后再操作。")
        case "RECONFIRM_NOT_AVAILABLE": return L10n.ui("重新确认已截止，请查看最新报名状态。")
        case "APPLICATION_ALREADY_EXISTS": return L10n.ui("已有报名，请从计划详情查看状态。")
        case "PLAN_BRIEFING_UNAVAILABLE": return L10n.ui("当前账号已无法查看这份行前卡。")
        default: return error.localizedDescription
        }
    }

    static func canUseOfflineAfter(_ error: Error) -> Bool {
        guard let failure = error as? URLError else { return false }
        return [
            .notConnectedToInternet, .networkConnectionLost, .timedOut,
            .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
            .dataNotAllowed, .internationalRoamingOff,
        ].contains(failure.code)
    }
}

struct HikingPlanInviteSummary: Decodable, Identifiable {
    let id: String
    let expiresAt: String
    let revokedAt: String?
}

extension HikingPlan {
    var canStartPersonalRecording: Bool {
        allowedActions.contains("briefing") && !allowedActions.contains("reconfirm")
            && !routeUnavailable
            && (lifecycle == "confirmed" || (visibility == "private" && lifecycle == "scheduled"))
    }
}
