import Foundation

struct HikingHomePlanSummary: Codable {
    let items: [HikingPlan]
    @HikingPlanDate var serverTime: Date?
}

struct HikingHomeItinerary: Identifiable {
    enum Action {
        case detail
        case briefing
        case edit
        case localDraft
    }

    let id: String
    let plan: HikingPlan?
    let title: String
    let subtitle: String
    let date: Date?
    let timeZone: TimeZone
    let action: Action
    let status: String
    let actionTitle: String
    let symbol: String
    let priority: Int

    var isUrgent: Bool { priority == 0 }

    static func plans(in summary: HikingHomePlanSummary, draft: HikingPlanDraft?, now: Date,
                      isCached: Bool) -> [Self] {
        let plans = summary.items.compactMap { itinerary(for: $0, now: now, isCached: isCached) }
        return plans.enumerated()
            .sorted { ($0.element.priority, $0.offset) < ($1.element.priority, $1.offset) }
            .map(\.element) + localDraft(draft, excluding: summary.items)
    }

    private static func itinerary(for plan: HikingPlan, now: Date, isCached: Bool) -> Self? {
        let slot: (status: String, action: Action, title: String, symbol: String, priority: Int)
        let meetup = plan.meetAt ?? plan.startsAt
        if plan.lifecycle == "cancelled" && plan.homeAttention == "plan_cancelled" {
            slot = (L10n.ui("行程已取消"), .detail, L10n.ui("查看变更"), "calendar.badge.minus", 0)
        } else if plan.homeAttention == "route_unavailable" {
            slot = (L10n.ui("参考线路有变化"), .detail, L10n.ui("查看变更"), "exclamationmark.triangle", 0)
        } else if plan.applicationStatus == "reconfirm", (plan.actionDueAt ?? .distantFuture) > now {
            slot = (L10n.ui("行程待重新确认"), .detail, L10n.ui("查看变更"), "calendar.badge.exclamationmark", 0)
        } else if plan.lifecycle == "draft" {
            slot = (L10n.ui("计划草稿"), .edit, L10n.ui("继续编辑"), "square.and.pencil", 3)
        } else if plan.applicationStatus == "pending", (meetup ?? .distantPast) > now {
            slot = (isCached ? L10n.ui("报名状态待更新") : L10n.ui("报名待审核"), .detail, L10n.ui("查看报名"), "hourglass", 2)
        } else if ["scheduled", "confirmed"].contains(plan.lifecycle),
                  plan.role == "organizer" || plan.applicationStatus == "accepted",
                  (plan.endsEta ?? plan.startsAt ?? .distantFuture) > now {
            let near = meetup.map { $0 > now && $0.timeIntervalSince(now) <= 86_400 } ?? false
            if plan.lifecycle == "scheduled", plan.visibility != "private" {
                slot = (isCached ? L10n.ui("成行状态待更新") : L10n.ui("等待成行"), .detail, L10n.ui("查看计划"), "clock", near ? 1 : 2)
            } else if plan.allowedActions.contains("briefing") {
                slot = (near && !isCached ? L10n.ui("即将集合") : L10n.ui("我的行程"), .briefing, L10n.ui("查看行前卡"), "checklist", near ? 1 : 2)
            } else {
                slot = (L10n.ui("我的行程"), .detail, L10n.ui("查看计划"), "calendar", 2)
            }
        } else {
            return nil
        }
        let context = [plan.destinationName, plan.displayRouteTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return Self(
            id: plan.id, plan: plan, title: plan.displayTitle, subtitle: context.joined(separator: " · "),
            date: plan.applicationStatus == "reconfirm" ? plan.actionDueAt ?? meetup : meetup, timeZone: plan.timeZone,
            action: slot.action, status: slot.status, actionTitle: slot.title, symbol: slot.symbol, priority: slot.priority
        )
    }

    private static func localDraft(_ draft: HikingPlanDraft?, excluding plans: [HikingPlan]) -> [Self] {
        guard let draft, !plans.contains(where: {
            $0.id == draft.planID || $0.clientUuid?.caseInsensitiveCompare(draft.clientUUID.uuidString) == .orderedSame
        })
        else { return [] }
        let fields = draft.fields
        let title = fields.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = [fields.destinationName, fields.routeTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return [Self(id: draft.clientUUID.uuidString.lowercased(), plan: nil, title: title.isEmpty ? L10n.ui("未命名计划") : title,
                     subtitle: context.joined(separator: " · "), date: fields.meetAt ?? fields.startsAt,
                     timeZone: fields.timeZone, action: .localDraft, status: L10n.ui("本机计划草稿"), actionTitle: L10n.ui("继续编辑"),
                     symbol: "square.and.pencil", priority: 3)]
    }
}
