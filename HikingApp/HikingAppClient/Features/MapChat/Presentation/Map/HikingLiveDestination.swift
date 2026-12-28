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

struct HikingGuestLiveMap: View {
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @StateObject private var layer = LiveAvatarLayer(load: { _ in nil })
    @State private var people = false
    @State private var comments = false
    @State private var detail: HikingPublishedRoute?

    var body: some View {
        HikingLiveDestination(layer: layer, destination: destination, routes: routes, selectRoute: selectRoute,
                              showPeople: $people, showDanmaku: $comments, showRoutes: .constant(true), detail: $detail)
            .navigationTitle(destination?.name ?? routes.first?.title ?? "现场地图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct HikingLiveDestination: View {
    @Namespace private var recordingZoom
    @ObservedObject var layer: LiveAvatarLayer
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
    var onProfile: (ChatAuthor) -> Void = { _ in }
    var sharing: ChatPublicShare?
    @Environment(ChatRuntime.self) private var runtime
    @State private var selectedID: String?
    @State private var didSelectInitialRoute = false
    @Binding var showRoutes: Bool
    @Binding var detail: HikingPublishedRoute?
    @State private var loaded: [HikingPublishedRoute]?
    @State private var failed = false
    @State private var retry = 0
    private var items: [HikingPublishedRoute] { loaded ?? routes }

    var body: some View {
        HikingLiveMapCanvas(layer: layer, people: people, destination: destination, routes: items,
                            areas: areas, places: places, now: now, selectedID: $selectedID,
                            showRoutes: $showRoutes,
                            showPeople: $showPeople, showDanmaku: $showDanmaku,
                            onProfile: onProfile, live: chatBar != nil,
                            sharing: composing ? nil : sharing,
                            comments: comments)
            .simultaneousGesture(TapGesture().onEnded {
                if composing {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
            })
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if !composing && layer.selection.isEmpty {
                        let route = showRoutes ? items.first { $0.versionId == selectedID } : nil
                        LiveMapRecordingButton(route: route, zoom: recordingZoom)
                            .id(route?.versionId)
                            .padding(.bottom, 6)
                    }
                    if showRoutes && !composing {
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
                    chatBar
                }.padding(.bottom, composing ? 0 : 8)
                .liveComposerVisibility(hidden: !layer.selection.isEmpty)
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
