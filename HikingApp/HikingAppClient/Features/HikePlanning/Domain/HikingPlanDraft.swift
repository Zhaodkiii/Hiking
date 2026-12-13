import Foundation

enum HikingPlanVisibility: String, Codable, CaseIterable, Identifiable {
    case privatePlan = "private"
    case publicPlan = "public"
    case invite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .privatePlan: "仅自己可见"
        case .publicPlan: "公开招募"
        case .invite: "邀请链接"
        }
    }
}

struct HikingPlanDraft: Codable, Equatable {
    var clientUUID = UUID()
    var planID: String?
    var revision: Int?
    var fields = Fields()
    var pending: Mutation?

    struct Mutation: Codable, Equatable {
        enum Kind: String, Codable { case create, update, publish }
        let kind: Kind
        let key: UUID
        let continuesToPublish: Bool
    }

    struct Fields: Codable, Equatable {
        var title = ""
        var intro = ""
        var destinationID: String?
        var destinationName: String?
        var calendarTeam: Bool?
        var routeVersionID: String?
        var routeID: String?
        var routeTitle: String?
        var routeType: String?
        var routeVersionNo: Int?
        var visibility = HikingPlanVisibility.privatePlan
        var startsAt: Date?
        var meetAt: Date?
        var endsEta: Date?
        var signupEndsAt: Date?
        var timezone = HikingPlanTimeZone.defaultZone.identifier
        var publicMeetArea = ""
        var requirements = ""
        var equipment = ""
        var transportNote = ""
        var cancellationNote = ""
        var minPeople = 2
        var maxPeople = 6
        var costLow = ""
        var costHigh = ""
        var meeting = HikingPlanMeeting()
        var changeReason = ""

        var timeZone: TimeZone { TimeZone(identifier: timezone) ?? HikingPlanTimeZone.defaultZone }
        var seatMinimum: Int { visibility == .privatePlan ? 1 : minPeople }
        var seatMaximum: Int { visibility == .privatePlan ? 1 : maxPeople }
        var costLowMinor: Int? { Self.fen(costLow) }
        var costHighMinor: Int? { Self.fen(costHigh) }
        var hasCost: Bool { costLowMinor != nil || costHighMinor != nil }

        private static func fen(_ text: String) -> Int? {
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            guard !normalized.isEmpty,
                  normalized.range(of: #"^\d{1,7}(\.\d{1,2})?$"#, options: .regularExpression) != nil,
                  let amount = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
            else { return nil }
            return NSDecimalNumber(decimal: amount * 100).intValue
        }

        mutating func selectDestination(_ destination: HikingDestination) {
            if destinationID != destination.id { clearRoute() }
            destinationID = destination.id
            destinationName = destination.name
        }

        mutating func selectRoute(_ route: HikingPublishedRoute) {
            routeVersionID = route.versionId
            routeID = route.id
            routeTitle = route.title
            routeType = route.routeType
            routeVersionNo = route.versionNo
        }

        mutating func clearRoute() {
            routeVersionID = nil
            routeID = nil
            routeTitle = nil
            routeType = nil
            routeVersionNo = nil
        }

        mutating func setSchedule(_ enabled: Bool, now: Date = .now) {
            guard enabled else {
                startsAt = nil
                meetAt = nil
                endsEta = nil
                signupEndsAt = nil
                return
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let today = calendar.startOfDay(for: now)
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(86_400)
            let start = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            startsAt = start
            meetAt = start.addingTimeInterval(-30 * 60)
            endsEta = start.addingTimeInterval(6 * 3_600)
            let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: today) ?? now
            signupEndsAt = max(evening, now.addingTimeInterval(60 * 60))
        }

        var itineraryErrors: [String] {
            var errors: [String] = []
            if destinationID == nil { errors.append("请选择徒步目的地。") }
            if visibility != .privatePlan && calendarTeam != true && routeVersionID == nil { errors.append("招募时请选择一条完整的公开线路。") }
            if let startsAt, let meetAt, let endsEta {
                if meetAt > startsAt { errors.append("集合时间应早于或等于出发时间。") }
                if endsEta <= startsAt { errors.append("预计结束时间应晚于出发时间。") }
                if visibility != .privatePlan, let signupEndsAt, signupEndsAt > meetAt { errors.append("报名截止时间应早于或等于集合时间。") }
            } else {
                errors.append("请设置集合、出发和预计结束时间。")
            }
            if visibility != .privatePlan && publicMeetArea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("请填写公开集合区域。")
            }
            if publicMeetArea.count > 160 { errors.append("公开集合区域最多 160 个字。") }
            if let address = meeting.address, address.count > 200 { errors.append("成员集合地址最多 200 个字。") }
            if [meeting.instructions, meeting.emergencyGuidance, transportNote].contains(where: { ($0?.count ?? 0) > 1_000 }) {
                errors.append("集合指引、应急联络指引和交通说明各限 1,000 个字。")
            }
            return errors
        }

        var recruitmentErrors: [String] {
            var errors: [String] = []
            if !(4...60).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count) {
                errors.append("请输入 4–60 个字的计划标题。")
            }
            if intro.count > 1_000 { errors.append("简介最多 1,000 个字。") }
            if [requirements, equipment, cancellationNote].contains(where: { $0.count > 1_000 }) {
                errors.append("报名要求、装备要求和取消安排各限 1,000 个字。")
            }
            if changeReason.count > 300 { errors.append("变更说明最多 300 个字。") }
            if visibility != .privatePlan && (minPeople < 2 || minPeople > maxPeople || maxPeople > 12) {
                errors.append("人数应在 2–12 人内，最少人数应小于或等于最多人数。")
            }
            if visibility != .privatePlan && signupEndsAt == nil { errors.append("请设置报名截止时间。") }
            if visibility != .privatePlan && calendarTeam != true && requirements.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("请填写报名要求。")
            }
            if visibility != .privatePlan && calendarTeam != true && equipment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("请填写装备与补给要求。")
            }
            if (!costLow.isEmpty && costLowMinor == nil) || (!costHigh.isEmpty && costHighMinor == nil) {
                errors.append("费用须为非负金额，最多保留两位小数。")
            }
            if let costLowMinor, let costHighMinor, costLowMinor > costHighMinor {
                errors.append("最低费用应小于或等于最高费用。")
            }
            return errors
        }
    }

    init() {}

    init(plan: HikingPlan) {
        clientUUID = plan.clientUuid.flatMap(UUID.init(uuidString:)) ?? UUID()
        planID = plan.id
        revision = plan.revision
        fields.calendarTeam = plan.calendarTeam
        fields.title = plan.title
        fields.intro = plan.intro ?? ""
        fields.destinationID = plan.destinationId
        fields.destinationName = plan.destinationName
        if let route = plan.route { fields.selectRoute(route) }
        fields.routeVersionID = plan.routeVersionId
        fields.routeID = plan.routeId
        fields.routeTitle = plan.displayRouteTitle
        fields.visibility = HikingPlanVisibility(rawValue: plan.visibility) ?? .privatePlan
        fields.startsAt = plan.startsAt
        fields.meetAt = plan.meetAt
        fields.endsEta = plan.endsEta
        fields.signupEndsAt = plan.signupEndsAt
        fields.timezone = plan.timeZone.identifier
        fields.publicMeetArea = plan.publicMeetArea ?? ""
        fields.requirements = plan.requirements ?? ""
        fields.equipment = plan.equipment ?? ""
        fields.transportNote = plan.transportNote ?? ""
        fields.cancellationNote = plan.cancellationNote ?? ""
        fields.minPeople = max(2, plan.minPeople ?? 2)
        fields.maxPeople = max(fields.minPeople, plan.maxPeople ?? 6)
        fields.costLow = plan.costLowMinor.map(Self.yuan) ?? ""
        fields.costHigh = plan.costHighMinor.map(Self.yuan) ?? ""
        fields.meeting = plan.meeting ?? HikingPlanMeeting()
    }

    private static func yuan(_ minor: Int) -> String {
        NSDecimalNumber(decimal: Decimal(minor) / 100).stringValue
    }
}

struct HikingPlanEditRequest: Encodable {
    let draft: HikingPlanDraft
    let isCreate: Bool

    enum CodingKeys: String, CodingKey {
        case clientUuid, revision, title, intro, destinationId, routeVersionId, visibility
        case startsAt, meetAt, endsEta, signupEndsAt, timezone, publicMeetArea, requirements
        case equipment, transportNote, cancellationNote, minPeople, maxPeople
        case costLowMinor, costHighMinor, currency, meeting, changeReason
    }

    func encode(to encoder: Encoder) throws {
        let fields = draft.fields
        var container = encoder.container(keyedBy: CodingKeys.self)
        if isCreate { try container.encode(draft.clientUUID, forKey: .clientUuid) }
        else { try container.encode(draft.revision, forKey: .revision) }
        try container.encode(fields.title.trimmingCharacters(in: .whitespacesAndNewlines), forKey: .title)
        try container.encode(fields.intro, forKey: .intro)
        try container.encode(fields.destinationID, forKey: .destinationId)
        try container.encode(fields.routeVersionID, forKey: .routeVersionId)
        try container.encode(fields.visibility.rawValue, forKey: .visibility)
        try container.encode(time(fields.startsAt), forKey: .startsAt)
        try container.encode(time(fields.meetAt), forKey: .meetAt)
        try container.encode(time(fields.endsEta), forKey: .endsEta)
        try container.encode(time(fields.signupEndsAt), forKey: .signupEndsAt)
        try container.encode(fields.timezone, forKey: .timezone)
        try container.encode(fields.publicMeetArea, forKey: .publicMeetArea)
        try container.encode(fields.requirements, forKey: .requirements)
        try container.encode(fields.equipment, forKey: .equipment)
        try container.encode(fields.transportNote, forKey: .transportNote)
        try container.encode(fields.cancellationNote, forKey: .cancellationNote)
        try container.encode(fields.seatMinimum, forKey: .minPeople)
        try container.encode(fields.seatMaximum, forKey: .maxPeople)
        try container.encode(fields.costLowMinor, forKey: .costLowMinor)
        try container.encode(fields.costHighMinor, forKey: .costHighMinor)
        try container.encode(fields.hasCost ? "CNY" : "", forKey: .currency)
        try container.encode(fields.meeting.isEmpty ? nil : MeetingFields(fields.meeting), forKey: .meeting)
        if !fields.changeReason.isEmpty { try container.encode(fields.changeReason, forKey: .changeReason) }
    }

    private func time(_ date: Date?) -> String? {
        date.map { HikingPlanDate.string($0, timeZone: draft.fields.timeZone) }
    }

    private struct MeetingFields: Encodable {
        let values: HikingPlanMeeting

        init(_ values: HikingPlanMeeting) { self.values = values }

        enum CodingKeys: String, CodingKey { case lon, lat, address, instructions, emergencyGuidance }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(values.lon, forKey: .lon)
            try container.encode(values.lat, forKey: .lat)
            try container.encode(values.address ?? "", forKey: .address)
            try container.encode(values.instructions ?? "", forKey: .instructions)
            try container.encode(values.emergencyGuidance ?? "", forKey: .emergencyGuidance)
        }
    }
}
