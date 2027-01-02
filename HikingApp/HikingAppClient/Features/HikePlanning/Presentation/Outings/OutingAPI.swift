import SwiftUI

enum OutingClock {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = HikingPlanTimeZone.defaultZone
        c.firstWeekday = 2
        return c
    }
    static var today: Date { calendar.startOfDay(for: Date()) }
    static var last: Date { add(366, to: today) }
    static func add(_ count: Int, to date: Date, unit: Calendar.Component = .day) -> Date {
        calendar.date(byAdding: unit, value: count, to: date) ?? date
    }
    static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = pattern
        return f
    }
    static func display(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }
    static let wire = formatter("yyyy-MM-dd")
    static let label = display("MMMEd")
    static let month = display("yMMMM")
    static let clock = formatter("HH:mm")
    static func time(_ value: String?) -> Date {
        clock.date(from: String((value ?? "08:00").prefix(5))) ?? Date()
    }
}

struct OutingPlace: Hashable {
    let id: String
    let name: String
}

struct OutingDay: Decodable {
    let day: String
    let count, teams, singles: Int
    struct Face: Decodable { let initial: String; let avatarUrl: String? }
    let faces: [Face]?
    let mine: Bool
    struct Membership: Decodable, Identifiable {
        let id, title: String
        let size: Int
        let organizer: Bool
    }
    var myPair: OutingCard? = nil
    var myTeams: [Membership]? = nil
}

nonisolated struct OutingPerson: Codable, Identifiable, Hashable, Sendable {
    let id, day, name, destinationId, destination, note: String
    let routeId, route, departure, avatarUrl: String?
    var look: TrailLook? = nil
    let mine, invites, visible: Bool
    let revision: Int
    @MainActor var place: OutingPlace { .init(id: destinationId, name: destination) }
    @MainActor var date: Date { OutingClock.wire.date(from: day) ?? OutingClock.today }
}

struct OutingData: Decodable {
    struct Route: Decodable, Identifiable { let id, title: String }
    let days: [OutingDay]
    struct Listing: Decodable, Identifiable {
        let id, title: String
        let departure, routeTitle: String?
        var visibility: String? = nil
        var day, area, routeId: String?
        let size, capacity: Int
        let member, pending: Bool
        var memberLooks: [TrailLook?]? = nil
    }
    let teams: [Listing]
    let people: [OutingPerson]
    let routes: [Route]
}

struct OutingInbox: Decodable {
    struct Invitation: Decodable, Identifiable {
        let id, title, name, day, destination, state: String
        let roomId, departure: String?
        let incoming: Bool
    }
    let people: [OutingPerson]
    let invitations: [Invitation]
}

struct OutingRequest: Encodable, Equatable {
    var id: String?
    var revision: Int?
    var destinationId: String?
    var day: String?
    var departure: String?
    var routeId: String?
    var note: String?
    var visible: Bool?
    var invites: Bool?
    var roomId: String?
}

struct OutingResult: Decodable {
    let token, id: String?
}

extension DestinationAPI {
    func outingCalendar(_ place: OutingPlace, _ date: Date, days: Int = 1, plaza: Bool = false) async throws -> OutingData {
        try await send("outings/calendar/", method: "GET",
                       query: ["destination_id": place.id, "day": OutingClock.wire.string(from: date), "days": String(days), "plaza": plaza ? "true" : nil],
                       body: nil as String?, authenticated: accountID != nil)
    }

    func outingInbox() async throws -> OutingInbox {
        try await send("outings/", method: "GET", body: nil as String?, authenticated: true)
    }

    @discardableResult
    func outing(_ action: String, _ request: OutingRequest, key: String = UUID().uuidString) async throws -> OutingResult {
        let result: OutingResult = try await send("outings/\(action)/", method: "POST", body: request, authenticated: true, key: key)
        if action != "contact" { PlazaCalendar.shared.invalidate() }
        return result
    }
}

func outingError(_ error: Error) -> String {
    if case DestinationAPIError.http(let status, let message) = error {
        switch message {
        case "ALREADY_IN_TEAM": return L10n.ui("这一天已有队伍，请先查看当天同行。")
        case "STRANGER_LIMIT_REACHED": return L10n.ui("等待对方回复后可继续聊天。")
        case "CONTACT_UNAVAILABLE": return L10n.ui("对方目前无法接收邀请。")
        case "DATE_RANGE": return L10n.ui("请选择今天起一年内的日期。")
        case "DEPARTURE_PASSED": return L10n.ui("出发时间已过，请重新选择时间。")
        case "ALREADY_REGISTERED": return L10n.ui("当天已登记，请在我的出行中修改。")
        case "FORMAL_ACCOUNT_REQUIRED": return L10n.ui("请先在账户中绑定正式登录方式。")
        default: break
        }
        if status == 409 || status == 404 { return L10n.ui("行程已变更或不再可用，请刷新后重试。") }
    }
    return error.localizedDescription
}

extension Color {
    static let outingGreen = Color(red: 0.025, green: 0.40, blue: 0.24)
}

struct OutingButton: ButtonStyle {
    var secondary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(secondary ? HikingHomeColor.ink : Color.white)
            .background(secondary ? HikingHomeColor.moss : Color.outingGreen, in: Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
    }
}

struct OutingSegments: View {
    let first: String
    let second: String
    @Binding var selection: Bool
    var body: some View {
        Picker(L10n.ui("切换视图"), selection: $selection) {
            Text(first).tag(false)
            Text(second).tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

struct OutingCard: Decodable, Identifiable, Equatable {
    let id, roomId, destinationId, destination, day, name, state: String
    let departure: String?
    let incoming: Bool
    var summary: String { destination + " · " + day }
}

struct OutingChatContext: Decodable {
    let cards: [OutingCard]
    let target: OutingPerson?
    let today: String
}

extension DestinationAPI {
    func outingContext(_ room: String, target: String?) async throws -> OutingChatContext {
        try await send("outings/chat/", method: "GET", query: ["room_id": room, "target": target],
                       body: nil as String?, authenticated: true)
    }
}
