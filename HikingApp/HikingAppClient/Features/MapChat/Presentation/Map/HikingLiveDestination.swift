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
            .toolbar(.hidden, for: .tabBar)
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
    @State private var showCards = true
    @State private var detail: HikingPublishedRoute?
    @State private var loaded: [HikingPublishedRoute]?
    @State private var failed = false
    @State private var retry = 0
    @Environment(\.verticalSizeClass) private var vertical
    private var items: [HikingPublishedRoute] { loaded ?? routes }

    var body: some View {
        HikingLiveMapCanvas(layer: layer, people: people, destination: destination, routes: items,
                            areas: areas, places: places, now: now, selectedID: $selectedID,
                            showCards: $showCards, showPeople: $showPeople, showDanmaku: $showDanmaku,
                            onMention: onMention, onProfile: onProfile, live: chatBar != nil,
                            sharing: composing ? nil : sharing)
            .simultaneousGesture(TapGesture().onEnded {
                if composing {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
            })
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if vertical != .compact || (!showCards && !composing) { comments }
                    if !composing && showCards {
                        if failed {
                            Button("线路未全部加载，轻点重试") { retry += 1 }
                                .font(.footnote.bold()).buttonStyle(.glass)
                        }
                        if !items.isEmpty || (!failed && loaded != nil) {
                            HikingLiveRouteCards(routes: items, selectedID: $selectedID,
                                                 peopleCount: chatBar != nil && showPeople ? people.count : nil, onOpen: { detail = $0 },
                                                 destination: destination)
                        } else if !failed {
                            ProgressView().padding().glassEffect()
                        }
                    }
                    chatBar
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
        let api = runtime.destinationAPI
        failed = false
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
                failed = true
                if result.isEmpty { result = fetched }
            }
        }
        loaded = result
        for index in result.indices where result[index].geometry == nil {
            guard !Task.isCancelled else { return }
            do {
                let full = try await api.routeVersion(result[index].versionId)
                try Task.checkCancellation()
                result[index] = full
                loaded = result
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
