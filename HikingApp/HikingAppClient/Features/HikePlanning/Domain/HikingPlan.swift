import CoreLocation
import Foundation

struct HikingPlan: Codable, Identifiable {
    let id: String
    let clientUuid: String?
    let title: String
    let intro: String?
    let destinationId: String?
    let destinationName: String?
    let routeVersionId: String?
    let routeId: String?
    let routeTitle: String?
    let routePreviewLines: [[[Double]]]?
    let difficulty: String?
    let visibility: String
    let lifecycle: String
    let joinState: String
    let revision: Int
    let itineraryRevision: Int
    @HikingPlanDate var startsAt: Date?
    @HikingPlanDate var meetAt: Date?
    @HikingPlanDate var endsEta: Date?
    @HikingPlanDate var signupEndsAt: Date?
    let timezone: String?
    let publicMeetArea: String?
    let requirements: String?
    let equipment: String?
    let transportNote: String?
    let cancellationNote: String?
    let cancelReason: String?
    let costLowMinor: Int?
    let costHighMinor: Int?
    let currency: String?
    let minPeople: Int?
    let maxPeople: Int?
    let seatsRemaining: Int?
    let affectedCount: Int?
    @HikingPlanDate var reconfirmDueAt: Date?
    let organizer: Organizer?
    let role: String?
    let applicationStatus: String?
    let needsAttention: Bool?
    let homeAttention: String?
    let homeNoticeId: String?
    @HikingPlanDate var actionDueAt: Date?
    let allowedActions: [String]
    @HikingPlanDate var createdAt: Date?
    @HikingPlanDate var updatedAt: Date?
    @HikingPlanDate var serverTime: Date?
    let routeAvailable: Bool
    let hasRoute: Bool
    let meeting: HikingPlanMeeting?

    struct Organizer: Codable {
        let id: Int64
        let displayName: String
    }

    var timeZone: TimeZone { timezone.flatMap(TimeZone.init(identifier:)) ?? HikingPlanTimeZone.defaultZone }
    var displayTitle: String { title.isEmpty ? L10n.ui("未命名计划") : title }
    var displayRouteTitle: String? { routeTitle?.isEmpty == false ? routeTitle : nil }

    /// Resolve only the exact public version pinned to this itinerary. A newer
    /// publication for the same route does not silently change the plan.
    func matchingPreview(_ candidate: HikingPublishedRoute?) -> HikingPublishedRoute? {
        guard hasRoute, routeAvailable, let candidate,
              candidate.id.lowercased() == routeId?.lowercased(),
              candidate.versionId.lowercased() == routeVersionId?.lowercased() else { return nil }
        return candidate
    }

    var routeUnavailable: Bool { hasRoute && !routeAvailable }

    var statusLabel: String {
        switch lifecycle {
        case "draft": L10n.ui("草稿")
        case "cancelled": L10n.ui("已取消")
        case "completed": L10n.ui("已结束")
        case "expired": L10n.ui("未成行")
        case "scheduled" where routeUnavailable,
             "confirmed" where routeUnavailable: L10n.ui("线路待更新")
        case "confirmed", "scheduled":
            recruitmentLabel
        default: L10n.ui("招募中")
        }
    }

    private var recruitmentLabel: String {
        if visibility == "private" { return lifecycle == "confirmed" ? L10n.ui("已成行") : L10n.ui("私人计划") }
        var parts: [String] = lifecycle == "confirmed" ? [L10n.ui("已成行")] : []
        let open = joinState == "open" && seatsRemaining != 0
        if visibility == "invite" {
            parts.append(L10n.ui("仅限邀请"))
        } else if visibility == "public" {
            parts.append(open ? L10n.ui("公开招募中") : L10n.ui("公开招募"))
        }
        if joinState != "open" { parts.append(L10n.ui("报名已关闭")) }
        else if seatsRemaining == 0 { parts.append(L10n.ui("已满员")) }
        return parts.joined(separator: " · ")
    }
}

struct HikingPlanMeeting: Codable, Equatable {
    var lon: Double?
    var lat: Double?
    var address: String?
    var instructions: String?
    var emergencyGuidance: String?

    var coordinate: CLLocationCoordinate2D? {
        guard let lon, let lat else { return nil }
        return HikingGeometry.coordinate([lon, lat])
    }

    var isEmpty: Bool {
        coordinate == nil && [address, instructions, emergencyGuidance].allSatisfy { $0?.isEmpty != false }
    }
}

enum HikingPlanTimeZone {
    static var defaultZone: TimeZone { TimeZone(identifier: "Asia/Shanghai") ?? .gmt }

    static func dateLabel(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMEdjm")
        return formatter.string(from: date)
    }
}

// S5 uses RFC 3339 timestamps. The route transport also decodes older non-date fields.
@propertyWrapper
struct HikingPlanDate: Codable {
    var wrappedValue: Date? = nil

    init(wrappedValue: Date? = nil) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { return }
        let wire = try container.decode(String.self)
        guard let date = Self.parse(wire) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid RFC 3339 timestamp")
        }
        wrappedValue = date
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let wrappedValue { try container.encode(Self.string(wrappedValue)) }
        else { try container.encodeNil() }
    }

    static func parse(_ value: String) -> Date? {
        fractional.date(from: value) ?? standard.date(from: value)
    }

    static func string(_ value: Date) -> String { standard.string(from: value) }

    static func string(_ value: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = .withInternetDateTime
        formatter.timeZone = timeZone
        return formatter.string(from: value)
    }

    private static let standard = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

extension KeyedDecodingContainer {
    func decode(_ type: HikingPlanDate.Type, forKey key: Key) throws -> HikingPlanDate {
        try decodeIfPresent(type, forKey: key) ?? HikingPlanDate()
    }
}

struct HikingPlanFilters: Equatable {
    var destinationId: String?
    var routeId: String?
    var region: String?
    var from: Date?
    var until: Date?
    var difficulty = ""
    var seatsAvailable = false
}
