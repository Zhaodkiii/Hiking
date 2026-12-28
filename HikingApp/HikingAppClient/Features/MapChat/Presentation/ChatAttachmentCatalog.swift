import CoreLocation
import Foundation
import CoreGraphics

/// Attachments only cache display summaries. Signed URLs, GPS coordinates, message
/// text and permission grants must not be copied to the discovery cache.
nonisolated enum AttachmentSource: String, CaseIterable, Sendable {
    case recent = "最近", favorites = "我的收藏", routes = "公开路线"
    case plans = "公开行程", organized = "我发起", joined = "我参加"
    case places = "本群地点", destinations = "公开地点", saved = "收藏"

    static func choices(_ name: String, hasRecent: Bool) -> [Self] {
        let recent: [Self] = hasRecent ? [.recent] : []
        switch name {
        case "路线": return recent + [.favorites, .routes]
        case "行程": return recent + [.plans, .organized, .joined]
        case "提到地点": return [.places, .destinations]
        case "收藏": return [.saved]
        default: return [.destinations]
        }
    }

    var publicCatalog: Bool { self == .routes || self == .destinations }
}

nonisolated struct AttachmentRead: Hashable, Sendable {
    let epoch: UUID
    let room: String
    let visibility: Int
    let source: AttachmentSource
    let query: String
    let cursor: String?
    var privateRevision = 0
}

nonisolated struct AttachmentSummary: Identifiable, Sendable {
    let id: String
    var title: String
    var subtitle: String
    var footnote: String?
    var icon: String
    var resource: ChatSharedResource?
    var path: [[CGPoint]] = []
    var saved: ChatSaved?
    var topicID: String?

    func matches(_ search: String) -> Bool {
        search.isEmpty || [title, subtitle, footnote ?? ""].contains { $0.localizedStandardContains(search) }
    }

    @MainActor static func recent(_ item: ChatSharedResource) -> Self? {
        guard item.unavailable != true, let title = item.title, !item.id.isEmpty else { return nil }
        let isPlan = item.planId != nil
        let detail = isPlan ? ChatDate.display(item.startsAt) : item.distanceM.map { String(format: "%.1f km", $0 / 1000) }
        return Self(id: item.id, title: title, subtitle: detail ?? L10n.ui("最近分享"), icon: isPlan ? "calendar" : "mountain.2", resource: item)
    }

    @MainActor static func route(_ route: HikingPublishedRoute) -> Self? {
        guard route.demo != true, route.coverage == "complete" else { return nil }
        var tags = [String(format: "%.1f km", route.distanceM / 1000)]
        if let ascent = route.ascentM { tags.append(String(format: L10n.ui("爬升 %.0f m"), ascent)) }
        if let seconds = route.estimatedDurationS { tags.append(L10n.ui("约 {1} 分钟", "\(max(1, seconds / 60))")) }
        let lines: [[CGPoint]] = (route.geometry?.lines ?? []).prefix(12).map { line in
            stride(from: 0, to: line.count, by: max(1, line.count / 60)).map { index in
                CGPoint(x: line[index].longitude, y: -line[index].latitude)
            }
        }
        return Self(id: route.id, title: route.title, subtitle: tags.joined(separator: " · "),
                    footnote: [route.destinationName, route.difficultyTitle].compactMap { $0 }.joined(separator: " · "),
                    icon: "mountain.2.fill",
                    resource: .init(type: "route", routeId: route.id, versionId: route.versionId), path: normalize(lines))
    }

    static func normalize(_ lines: [[CGPoint]]) -> [[CGPoint]] {
        let all = lines.flatMap { $0 }
        guard let x = all.map(\.x).min(), let y = all.map(\.y).min(),
              let maxX = all.map(\.x).max(), let maxY = all.map(\.y).max() else { return [] }
        let w = maxX - x, h = maxY - y, side = max(w,h)
        guard side > 0, side.isFinite else { return [] }
        return lines.map { line in line.map { CGPoint(x: ($0.x-x-w/2)/side+0.5, y: ($0.y-y-h/2)/side+0.5) } }
    }

    @MainActor static func plan(_ plan: HikingPlan) -> Self? {
        guard plan.visibility == "public", ["scheduled","confirmed"].contains(plan.lifecycle),
              let start = plan.startsAt, start > Date(), plan.routeAvailable != false,
              plan.lifecycle == "confirmed" || (plan.meetAt ?? start) > Date() else { return nil }
        let time = HikingPlanTimeZone.dateLabel(start, timeZone: plan.timeZone)
        var details = [plan.organizer?.displayName, plan.statusLabel].compactMap { $0 }
        if let seats = plan.seatsRemaining, let total = plan.maxPeople {
            details.append(L10n.ui("{1}/{2} 人", "\(max(0, total - seats))", "\(total)"))
        }
        return Self(id: plan.id, title: plan.displayTitle, subtitle: time, footnote: details.joined(separator: " · "),
                    icon: "calendar", resource: .init(type: "plan", planId: plan.id))
    }
}

nonisolated struct AttachmentPage: Sendable {
    var items: [AttachmentSummary]
    var next: String?
    var cached = false

    func merging(_ page: Self) -> Self {
        var seen = Set<String>()
        return Self(items: (items + page.items).filter { seen.insert($0.id).inserted },
                    next: next == page.next ? nil : page.next, cached: cached || page.cached)
    }
}

@MainActor
final class ChatAttachmentCatalog {
    // Per-runtime owner: an old login cannot supply data to another login.
    private static let owners = NSMapTable<ChatRuntime, ChatAttachmentCatalog>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    static func instance(_ runtime: ChatRuntime) -> ChatAttachmentCatalog {
        if let existing = owners.object(forKey: runtime) { return existing }
        let created = ChatAttachmentCatalog()
        owners.setObject(created, forKey: runtime)
        return created
    }
    private var tasks = [AttachmentRead: Task<AttachmentPage, Error>]()
    private var pages = [AttachmentRead: (Date, AttachmentPage)]()

    func snapshot(_ key: AttachmentRead) -> AttachmentPage? {
        pages = pages.filter { $0.value.0 > Date() && $0.key.epoch == key.epoch }
        return pages[key]?.1
    }

    func read(_ key: AttachmentRead, refresh: Bool,
              fetch: @escaping @MainActor () async throws -> AttachmentPage) async throws -> AttachmentPage {
        if let active = tasks[key] { return try await active.value }
        if !refresh, let value = snapshot(key) { return value }
        let task = Task { try await fetch() }
        tasks[key] = task
        defer { tasks[key] = nil }
        do {
            let page = try await task.value
            if key.source != .saved && !page.cached {
                if pages.count >= 20, let oldest = pages.min(by: { $0.value.0 < $1.value.0 })?.key { pages[oldest] = nil }
                pages[key] = (Date().addingTimeInterval(30), page)
            }
            return page
        } catch {
            pages[key] = nil
            throw error
        }
    }

    static func fetch(_ key: AttachmentRead, runtime: ChatRuntime) async throws -> AttachmentPage {
        let api = runtime.destinationAPI
        let cursor = key.cursor
        var cached = false
        switch key.source {
        case .places:
            let room: ChatRoom = try await runtime.api.get("rooms/\(key.room)/")
            guard room.id == key.room, room.visibilityRevision == key.visibility else { throw ChatFailure.stale }
            return topics(room)
        case .destinations:
            let data = try await api.destinations(query: key.query, cursor: cursor, onCache: { cached = $0 != nil })
            let rows = data.items.filter { $0.status == "published" }.map { place in
                AttachmentSummary(id: place.id, title: place.name, subtitle: L10n.ui("{1} 条公开路线", "\(place.publishedRouteCount)"),
                                  icon: "mappin.and.ellipse", resource: .init(type: "destination", destinationId: place.id))
            }
            return AttachmentPage(items: rows, next: data.nextCursor, cached: cached)
        case .favorites:
            let data = try await api.favorites(cursor: cursor)
            let routes = data.items.compactMap { $0.available ? $0.route : nil }
            return AttachmentPage(items: routes.compactMap { .route($0) }, next: data.nextCursor)
        case .routes:
            let data = try await api.homeRoutes(query: key.query, limit: 30, cursor: cursor, onCache: { cached = $0 != nil })
            return AttachmentPage(items: data.items.compactMap { .route($0) }, next: data.nextCursor, cached: cached)
        case .organized, .joined, .plans:
            let page: HikingPage<HikingPlan>
            if key.source == .plans {
                page = try await api.plans(cursor: cursor)
            } else {
                page = try await api.myPlans(scope: key.source == .organized ? "organized" : "joined", cursor: cursor)
            }
            return AttachmentPage(items: page.items.compactMap { .plan($0) }, next: page.nextCursor)
        case .saved:
            let store = try await runtime.store()
            let checkpoint = try await store.privateCursor()
            let page: ChatResultPage<ChatSaved> = try await runtime.api.get("me/saved/", query: ["cursor":cursor])
            guard runtime.generation == key.epoch, runtime.personalRevision == key.privateRevision else { throw ChatFailure.stale }
            try await store.indexSaved(page.items, after: checkpoint)
            return AttachmentPage(items: page.items.map { row in
                AttachmentSummary(id: row.id, title: row.message?.shortText ?? L10n.ui("内容已不可用"), subtitle: L10n.ui("我的收藏"),
                                  icon: row.message == nil ? "lock" : "star.fill", resource: row.message?.resource, saved: row)
            }, next: page.next)
        case .recent: return AttachmentPage(items: [])
        }
    }

    static func topics(_ room: ChatRoom) -> AttachmentPage {
        AttachmentPage(items: (room.places ?? []).map {
            AttachmentSummary(id: $0.id, title: $0.name, subtitle: room.title, icon: "at", topicID: $0.id)
        })
    }
}
