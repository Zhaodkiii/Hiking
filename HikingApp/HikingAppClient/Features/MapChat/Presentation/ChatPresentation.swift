import SwiftUI

extension View {
    func chatNotice(_ notice: Binding<String?>) -> some View {
        alert(L10n.ui("消息提示"), isPresented: Binding(
            get: { notice.wrappedValue != nil },
            set: { if !$0 { notice.wrappedValue = nil } }
        )) {
            Button(L10n.ui("好"), role: .cancel) { notice.wrappedValue = nil }
        } message: { Text(notice.wrappedValue ?? "") }
    }
}

enum ChatDate {
    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date(value, strategy: .iso8601)) ??
            (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }

    static func display(_ value: String?, compact: Bool = false) -> String {
        guard let date = parse(value) else { return "" }
        let today = Calendar.current.isDateInToday(date)
        return date.formatted(date: today ? .omitted : .abbreviated,
                              time: compact && !today ? .omitted : .shortened)
    }
}

/// Different chat scopes can issue different avatar URLs for the same person.
struct ChatPortrait: View {
    let name: String
    var url: String?
    var size: CGFloat = 38
    var live = true
    var look: TrailLook? = nil

    // Use the whole display name so common initials such as 小 and 阿
    // still get distinguishable fallback portraits when avatars are private.
    private var fallback: Color {
        let colors: [Color] = [Color(red: 0.03, green: 0.41, blue: 0.27),
                               Color(red: 0.14, green: 0.34, blue: 0.58),
                               Color(red: 0.50, green: 0.30, blue: 0.13),
                               Color(red: 0.41, green: 0.27, blue: 0.57),
                               Color(red: 0.11, green: 0.41, blue: 0.47)]
        let index = name.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % colors.count }
        return colors[index]
    }

    var body: some View {
        ZStack {
            if live {
                Circle().fill(fallback.gradient)
                Text(name.suffix(1)).font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                Circle().fill(.teal.opacity(0.15))
                Text(name.suffix(1)).font(.headline).foregroundStyle(.teal)
            }
            AvatarPhoto(url: url, look:look)
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityElement(children: .ignore).accessibilityLabel(name)
    }
}

/// Cursor requests are bound to the current query. A superseded request cannot append stale rows.
@Observable @MainActor
final class ChatPages<Row: Identifiable & Decodable> {
    private struct Page: Decodable {
        var items: [Row]
        var nextCursor: String?
    }

    private var generation = UUID()
    private var consumed: Set<String> = []
    private(set) var items: [Row] = []
    private(set) var cursor: String?
    private(set) var loading = false
    private(set) var errorMessage: String?

    func load(_ api: ChatAPI, _ path: String, query: [String: String?] = [:], more: Bool = false) async {
        if more && (loading || cursor == nil) { return }
        let id = UUID()
        generation = id
        loading = true
        errorMessage = nil
        var parameters = query
        if more { parameters["cursor"] = cursor }
        else { consumed = [] }
        defer { if generation == id { loading = false } }
        do {
            let page: Page = try await api.get(path, query: parameters)
            guard generation == id, !Task.isCancelled else { return }
            if more, let cursor { consumed.insert(cursor) }
            if let next = page.nextCursor, consumed.contains(next) { throw ChatFailure.protocolMismatch }
            var seen = Set<Row.ID>()
            items = ((more ? items : []) + page.items).filter { seen.insert($0.id).inserted }
            cursor = page.nextCursor
        } catch {
            if generation == id, !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}

struct ChatPageFooter<Row: Identifiable & Decodable>: View {
    let pages: ChatPages<Row>
    let reload: (Bool) async -> Void

    var body: some View {
        if pages.loading {
            ProgressView().frame(maxWidth: .infinity)
        } else if let message = pages.errorMessage {
            Button { Task { await reload(false) } } label: {
                Label(message + L10n.ui(" · 重试"), systemImage: "arrow.clockwise")
            }
        } else if pages.cursor != nil {
            Button(L10n.ui("加载更多")) { Task { await reload(true) } }
        }
    }
}

/// The server decides the quota and permissions. A missing peer or a stale capability
/// must never re-enable input in a direct conversation.
extension ChatRoom {
    var chatAllowsSend: Bool {
        guard teamEnded != true, state == "open", capabilities.contains("send"), !capabilities.contains("muted") else { return false }
        if type != "direct" { return true }
        guard let peer, peer.canSend else { return false }
        switch peer.chatMode {
        case "mutual", "replied", "reply_available": return true
        case "limited": return (peer.remaining ?? 0) > 0
        default: return false
        }
    }

    var chatRestriction: String {
        if teamEnded == true { return L10n.ui("队伍已结束，仅可查看聊天记录") }
        if state == "archived" { return L10n.ui("会话已归档，仅可查看聊天记录") }
        if state == "read_only" || state == "closed" { return L10n.ui("当前会话只读") }
        switch peer?.reason {
        case "CONTACT_UNAVAILABLE": return L10n.ui("暂时无法向对方发送私聊")
        case "MUTED": return L10n.ui("你已被禁言，暂时无法发送消息")
        default: return capabilities.contains("muted") ? L10n.ui("你已被禁言，暂时无法发送消息") : L10n.ui("当前会话暂不可发送")
        }
    }

    var chatIsStranger: Bool { type == "direct" && peer?.foldMedia != false }
    var chatAllowsReaction: Bool { chatAllowsSend && !chatIsStranger && capabilities.contains("react") }

    var chatHasPinTool: Bool {
        chatAllowsSend && type == "team" && team?.routeVersionId != nil && capabilities.contains("team_pin")
    }
}

extension ChatThread {
    func matches(_ category: String, search: String) -> Bool {
        folder == "main" && (category == "all" || type == category || (category == "unread" && unread > 0)) &&
            (search.isEmpty || title.localizedStandardContains(search))
    }
}
