import SwiftUI

/// Only the first position snapshot can choose the default for this visit.
enum LiveRouteVisibility {
    case waiting, preview, shown, hidden

    var visible: Bool {
        get { self == .shown || self == .preview }
        set { self = newValue ? .shown : .hidden }
    }

    mutating func receive(_ people: [LivePerson], now: Date) {
        guard self == .waiting || self == .preview else { return }
        visible = !people.contains { !$0.isMine && $0.expiresAt > now }
    }
}

@MainActor enum LiveRouteLoader {
    static func load(api: DestinationAPI, destination: HikingDestination?, routes: [HikingPublishedRoute],
                     loaded: Binding<[HikingPublishedRoute]?>, failed: Binding<Bool>) async {
        failed.wrappedValue = false
        var result = routes
        if let destination {
            var seen = Set<String>()
            var cursors = Set<String>()
            var cursor: String?
            var fetched = [HikingPublishedRoute]()
            do {
                repeat {
                    let page = try await api.routes(destination: destination.id, cursor: cursor)
                    try Task.checkCancellation()
                    fetched += page.items.filter { seen.insert($0.versionId).inserted }
                    guard let next = page.nextCursor, cursors.insert(next).inserted else { break }
                    cursor = next
                } while cursor != nil
                result = fetched
            } catch {
                guard !Task.isCancelled else { return }
                failed.wrappedValue = true
                if result.isEmpty { result = fetched }
            }
        }
        loaded.wrappedValue = result
    }
}

extension View {
    // Keep the same composer alive so unsent text and photo attachments survive opening the people panel.
    func liveComposerVisibility(hidden: Bool) -> some View {
        frame(height: hidden ? 0 : nil)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}
