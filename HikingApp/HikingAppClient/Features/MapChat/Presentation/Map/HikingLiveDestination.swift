import SwiftUI

struct HikingGuestLiveMap: View {
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @StateObject private var layer = LiveAvatarLayer(load: { _ in nil })
    @State private var people = false
    @State private var comments = false

    var body: some View {
        HikingLiveDestination(layer: layer, destination: destination, routes: routes, selectRoute: selectRoute,
                              showPeople: $people, showDanmaku: $comments)
            .navigationTitle(destination?.name ?? routes.first?.title ?? "现场地图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct HikingLiveDestination: View {
    let layer: LiveAvatarLayer
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @Binding var showPeople: Bool
    @Binding var showDanmaku: Bool
    var people: [LivePerson] = []
    var initialRouteID: String? = nil
    var areas: [ChatArea] = []
    var places: [ChatPlace] = []
    var now = Date()
    var composing = false
    var comments: AnyView?
    var chatBar: AnyView?
    var onMention: (String) -> Void = { _ in }
    var onProfile: (ChatAuthor) -> Void = { _ in }
    var sharing: ChatPublicShare?
    @Environment(ChatRuntime.self) private var runtime
    @State private var selectedID: String?
    @State private var didSelectInitialRoute = false
    @State private var selectedRouteMode: Bool?
    private var routeMode: Bool { selectedRouteMode ?? (chatBar == nil || initialRouteID != nil) }
    @State private var detail: HikingPublishedRoute?
    @State private var loaded: [HikingPublishedRoute]?
    @State private var failed = false
    @State private var retry = 0
    @Environment(\.verticalSizeClass) private var vertical
    private var items: [HikingPublishedRoute] { loaded ?? routes }

    var body: some View {
        HikingLiveMapCanvas(layer: layer, people: people, destination: destination, routes: items,
                            areas: areas, places: places, now: now, selectedID: $selectedID,
                            routeMode: Binding(get: { routeMode }, set: { selectedRouteMode = $0 }),
                            showPeople: $showPeople, showDanmaku: $showDanmaku,
                            onMention: onMention, onProfile: onProfile, live: chatBar != nil,
                            sharing: composing ? nil : sharing,
                            hasFullVersions: destination != nil && loaded != nil && !failed)
            .simultaneousGesture(TapGesture().onEnded {
                if composing {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
            })
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if !routeMode && (vertical != .compact || !composing) { comments }
                    if routeMode {
                        if failed {
                            Button("线路未全部加载，轻点重试") { retry += 1 }
                                .font(.footnote.bold()).buttonStyle(.glass)
                        }
                        if !items.isEmpty || (!failed && loaded != nil) {
                            HikingLiveRouteCards(routes: items, selectedID: $selectedID,
                                                 onOpen: { detail = $0 },
                                                 destination: destination)
                        } else if !failed {
                            ProgressView().padding().glassEffect()
                        }
                    }
                    chatBar?.liveComposerVisibility(hidden: routeMode)
                }.padding(.bottom, composing ? 0 : 8)
            }
            .navigationDestination(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
                if let detail {
                    HikingPublishedRouteView(api: runtime.destinationAPI, initial: detail, selectRoute: selectRoute, fromLiveMap: true)
                }
            }
            .onAppear {
                guard !didSelectInitialRoute else { return }
                didSelectInitialRoute = true
                if let initialRouteID { selectedID = initialRouteID }
                else if destination == nil && routes.count == 1 { selectedID = routes.first?.versionId }
            }
            .task(id: "\(destination?.id ?? "")-\(retry)") {
                await loadRoutes()
            }
    }

    private func loadRoutes() async {
        await LiveRouteLoader.load(api: runtime.destinationAPI, destination: destination, routes: routes,
                                   loaded: $loaded, failed: $failed)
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
                // Keep known geometry while the list endpoint supplies summaries.
                // Dropping it would zoom out to the place and reframe per download.
                let known = Dictionary(routes.map { ($0.versionId, $0) }, uniquingKeysWith: { first, _ in first })
                result = fetched.map { item in
                    if item.geometry == nil, let geometry = known[item.versionId]?.geometry {
                        return item.replacingGeometry(geometry)
                    }
                    return item
                }
            } catch {
                guard !Task.isCancelled else { return }
                failed.wrappedValue = true
                if result.isEmpty { result = fetched }
            }
        }
        loaded.wrappedValue = result
        for index in result.indices where result[index].geometry == nil {
            guard !Task.isCancelled else { return }
            do {
                let full = try await api.routeVersion(result[index].versionId)
                try Task.checkCancellation()
                result[index] = full
                loaded.wrappedValue = result
            } catch {
                if !Task.isCancelled { failed.wrappedValue = true }
            }
        }
    }
}

extension View {
    // Keep the same composer alive so unsent text and photo attachments survive a mode switch.
    func liveComposerVisibility(hidden: Bool) -> some View {
        frame(height: hidden ? 0 : nil)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}
