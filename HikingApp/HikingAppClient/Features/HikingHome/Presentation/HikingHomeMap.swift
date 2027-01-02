import MapKit
import SwiftUI

struct HikingHomeMapLocation {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

struct HikingHomeMap: View {
    var searchSession: HomeSearchSession? = nil
    private var search: HomeSearchSession? { liveGroup == nil ? searchSession : nil }
    let preview: HomeBrowsePreview?
    var photoPin: HomePhotoPin? = nil
    var previewStops: ((PublicRouteStops) -> Void)? = nil
    let groups: [HomeExploreGroup]
    var markers: [HikingDestination] = []
    let launch: HomeMapLaunch
    let region: String
    let loading: Bool
    @Binding var layer: HomeLayer
    @Binding var area: MKMapRect?
    @Binding var selection: String?
    let account: () -> Void
    let controlsInset: CGFloat
    let locationTarget: HikingHomeMapLocation?
    @Binding var liveGroup: HomeExploreGroup?
    @Binding var requestedPlace: HomeExploreGroup?
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var standaloneExit: (() -> Void)? = nil

    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var avatars = LiveAvatarLayer()
    @State private var live = RecordingLiveSession()
    @State private var initializedStandalone = false
    @State private var choices: [HomeExploreGroup] = []
    @State private var reset = 0
    @State private var satellite = false
    @State private var locating = false
    @State private var locationFailed = false
    @State private var target: HikingHomeMapLocation?
    @State private var selectedID: String?
    @State private var routesVisibility = LiveRouteVisibility.shown
    @State private var showPeople = true
    @State private var loaded: [HikingPublishedRoute]?
    @State private var failed = false
    @State private var retry = 0
    @State private var connection: String?
    @State private var reconnect = 0
    @State private var placeDetail = false
    @State private var routeDetail: HikingPublishedRoute?
    @State private var liveStop: PublicRouteStops?
    @State private var livePhotoPin: HomePhotoPin?
    @State private var liveCluster: PublicRouteStops?

    private func showLiveStops(_ stops: PublicRouteStops?) {
        livePhotoPin = nil
        liveStop = nil
        liveCluster = nil
        guard let stops, !stops.points.isEmpty, stops.route.versionId == selectedID else { return }
        if stops.isCluster { liveCluster = stops }
        else { liveStop = stops }
    }

    private var activePhotoPin: HomePhotoPin? {
        if liveGroup != nil {
            guard routesVisibility.visible, !live.composing, avatars.selection.isEmpty,
                  livePhotoPin?.route.versionId == selectedID else { return nil }
            return livePhotoPin
        }
        return mapPreview?.route?.versionId == photoPin?.route.versionId ? photoPin : nil
    }

    private var stopHandler: ((PublicRouteStops) -> Void)? {
        if liveGroup != nil { return { showLiveStops($0) } }
        return mapPreview?.route == nil ? nil : previewStops
    }
    @State private var directTarget: OutingPerson?
    @State private var sharingSheet = false
    @State private var shareMinutes = 0
    @State private var stopSharing: Task<Void, Never>?

    private var place: HikingDestination? { liveGroup?.place }
    private var items: [HikingPublishedRoute] {
        if let search { return search.visibleRoutes }
        if let liveGroup { return loaded ?? liveGroup.routes }
        return preview?.group.routes ?? []
    }
    private var mapPreview: HomeBrowsePreview? {
        search == nil && liveGroup == nil ? preview : nil
    }

    private var mapRouteID: Binding<String?> {
        if let search { return .constant(search.selected?.routes.first?.versionId) }
        if let mapPreview { return .constant(mapPreview.route?.versionId) }
        return Binding(get: { selectedID }, set: { id in
            if id != selectedID { routesVisibility = .shown }
            selectedID = id
        })
    }

    private var browse: HomeMapBrowse {
        HomeMapBrowse(groups: search?.groups ?? groups, markers: search == nil ? markers : [], focus: liveGroup?.id ?? mapPreview?.focusID,
                      mode: liveGroup == nil ? .explore : .live,
                      satellite: satellite, location: target, reset: reset, select: enter,
                      choose: { choices = $0 }, updateArea: { area = $0 }, closePreview: { selection = mapPreview?.parentID },
                      opening: launch.opening, loading: loading, bottom: controlsInset, region: region,
                      interrupt: { launch.interrupt() }, search: search, preview: mapPreview, photoPin: activePhotoPin,
                      previewStops: stopHandler,
                      focusRoute: { selection = $0 })
    }

    private var mapWithControls: some View {
        canvas
            .overlay(alignment: .top) {
                if let liveGroup { header(liveGroup.place).transition(.opacity) }
                else if let search {
                    if !search.term.isEmpty {
                        HStack {
                            if let visibleArea = search.pendingArea {
                                Button(L10n.ui("搜索此区域"), systemImage: "magnifyingglass") {
                                    if let rect = visibleArea(controlsInset) { search.setArea(rect) }
                                }
                            }
                            if search.area != nil && search.regionWindow == nil {
                                Button(L10n.ui("清除范围"), systemImage: "xmark.circle") { search.setArea(nil) }
                            }
                        }
                        .buttonStyle(.glass).controlSize(.regular).padding(.top, 10)
                    }
                } else { exploreHeader }
            }
            .overlay(alignment: .bottom) {
                if let liveGroup {
                    bottom(liveGroup.place)
                        .liveComposerVisibility(hidden: !avatars.selection.isEmpty)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if selection == nil && search == nil {
                    HStack {
                        Spacer()
                        Button(L10n.ui("定位到我"), systemImage: "location") { launch.interrupt(); locating = true }
                            .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).buttonBorderShape(.circle)
                            .disabled(locating)
                    }.padding(.trailing, 16).padding(.bottom, controlsInset + 12)
                }
            }
            .onAppear {
                guard standaloneExit != nil, !initializedStandalone, let liveGroup else { return }
                initializedStandalone = true
                configureLive(liveGroup)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: place?.id)
            .sensoryFeedback(.selection, trigger: place?.id)
            .accessibilityHidden(!choices.isEmpty)
            .allowsHitTesting(choices.isEmpty)
            .overlay(alignment: .top) {
                if !choices.isEmpty {
                    HomeMapChoiceMenu(choices: choices, dismiss: { choices = [] }, select: enter)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: choices.isEmpty)
    }

    private var mapWithSelection: some View {
        mapWithControls
            .sheet(item: $liveCluster) { stops in
                HomeRouteStopDetail(stops: stops, api: runtime.destinationAPI)
            }
            .onChange(of: selectedID) { showLiveStops(nil) }
            .onChange(of: routesVisibility.visible) { if !routesVisibility.visible { showLiveStops(nil) } }
            .onChange(of: requestedPlace?.id) {
                guard let group = requestedPlace else { return }
                requestedPlace = nil
                enter(group)
            }
            .onChange(of: search?.frameID) { choices = [] }
            .onChange(of: layer) { choices = [] }
            .alert(L10n.ui("暂时无法定位"), isPresented: $locationFailed) {
                if CLLocationManager().authorizationStatus == .denied {
                    Button(L10n.ui("打开设置")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } else {
                    Button(L10n.ui("重试")) { locating = true }
                }
                Button(L10n.ui("继续浏览"), role: .cancel) {}
            } message: {
                Text(L10n.ui("请检查定位权限和信号。你也可以手动选择地区。"))
            }
            .task(id: locating) {
                guard locating else { return }
                defer { locating = false }
                do {
                    let fix = try await ChatLocationProbe().sample()
                    if !Task.isCancelled && place == nil { target = .init(coordinate: fix.coordinate) }
                } catch {
                    if !Task.isCancelled {
                        if case .pending = launch.opening { launch.opening = .overview }
                        locationFailed = true
                    }
                }
            }
            .onChange(of: locationTarget?.id) { launch.interrupt(); target = locationTarget; selection = nil }
    }

    var body: some View {
        mapWithSelection
            .task(id: "\(place?.id ?? "")-\(retry)") {
                guard let place, loaded == nil || failed else { return }
                // A complete explore group already has all overview paths. The place
                // endpoint would download every full track just to show this overview.
                if let routes = liveGroup?.routes, !routes.isEmpty,
                   routes.count == place.publishedRouteCount,
                   routes.allSatisfy({ $0.geometry != nil }) { return }
                await LiveRouteLoader.load(api: runtime.destinationAPI, destination: place, routes: liveGroup?.routes ?? [],
                                           loaded: $loaded, failed: $failed)
            }
            .modifier(HomeMapTeams(live: live, destinationID: place?.id))
            .modifier(HomeLiveHost(live: live, place: place, routes: items, selectRoute: selectRoute,
                                   directTarget: $directTarget, connection: $connection,
                                   reconnect: reconnect, showPeople: showPeople, routesVisibility: $routesVisibility,
                                   viewingDetail: { placeDetail || routeDetail != nil }, exit: exit))
            .task(id: place?.id) {
                guard place != nil, routesVisibility == .waiting else { return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled, routesVisibility == .waiting { routesVisibility = .preview }
            }
            .onChange(of: place?.id) { old, new in
                guard let old, old != new else { return }
                avatars.dismiss()
                if live.lastPlace?.destinationId.caseInsensitiveCompare(old) == .orderedSame { live.leave() }
            }
            .onChange(of: runtime.destinationAPI.accountID) { avatars.dismiss() }
            .navigationDestination(isPresented: $placeDetail) {
                if let place {
                    HikingDestinationDetailView(api: runtime.destinationAPI, initial: place, selectRoute: selectRoute)
                        .environment(\.homeLiveReturn, HomeLiveReturn(placeID: place.id) { route in
                            if let route, items.contains(where: { $0.versionId == route.versionId }) {
                                selectedID = route.versionId
                                routesVisibility = .shown
                            }
                            placeDetail = false
                        })
                        .toolbar(.visible, for: .navigationBar)
                }
            }
            .navigationDestination(isPresented: Binding(get: { routeDetail != nil }, set: { if !$0 { routeDetail = nil } })) {
                if let routeDetail {
                    HikingPublishedRouteView(api: runtime.destinationAPI, initial: routeDetail,
                                             selectRoute: selectRoute, fromLiveMap: true)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
            .sheet(isPresented: $sharingSheet) { sharingOptions }
    }

    private var inCurrentPlace: Bool {
        guard let place else { return false }
        return live.room?.destinationId?.caseInsensitiveCompare(place.id) == .orderedSame
    }

    private var mapComments: AnyView? {
        guard let room = live.room else { return nil }
        return AnyView(LiveMapComments(enabled: live.commentsEnabled,
                                       open: openChat, inset: 0, session: live.session,
                                       inspect: { live.member = $0 }).id(room.id))
    }

    private var canvas: some View {
        HikingLiveMapCanvas(layer: avatars, people: showPeople && !runtime.offline && inCurrentPlace ? live.placePeople : [],
                            destination: place ?? mapPreview?.group.place, routes: items, places: live.room?.places ?? [],
                            now: live.locationTime, selectedID: mapRouteID,
                            showRoutes: $routesVisibility.visible,
                            showPeople: $showPeople, showDanmaku: $live.commentsEnabled,
                            onProfile: { live.member = $0 },
                            hasRoom: live.room != nil, home: browse, comments: mapComments, live: place == nil ? nil : live)
            .environment(\.openOutingChat, { room, person in
                directTarget = person
                live.sharing.stop()
                live.privateRoom = room
            })
            .simultaneousGesture(TapGesture().onEnded {
                if live.composing { endEditing() }
            })
    }

    private func enter(_ group: HomeExploreGroup) {
        if let search, group.place == nil { search.select(group); return }
        guard place == nil else { return }
        guard group.place != nil else { selection = group.target; return }
        search?.focused = false
        if search == nil { selection = nil }
        configureLive(group)
        liveGroup = group
    }

    private func configureLive(_ group: HomeExploreGroup) {
        loaded = nil
        failed = false
        connection = nil
        routesVisibility = group.place == nil || runtime.offline || runtime.destinationAPI.accountID == nil ? .shown : .waiting
        showPeople = true
        selectedID = group.routes.count == 1 && (group.place == nil || group.place?.publishedRouteCount == 1) ? group.routes.first?.versionId : nil
    }

    private func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func exit() {
        showLiveStops(nil)
        endEditing()
        stopSharing?.cancel()
        avatars.dismiss()
        live.leave()
        liveGroup = nil
        selectedID = nil
        loaded = nil
        standaloneExit?()
    }

    private func openTeams() {
        guard runtime.destinationAPI.accountID != nil else { planning.signIn(); return }
        guard live.checkTeamSwitch() else { return }
        live.present(.team(.join))
    }

    private var exploreHeader: some View {
        HStack {
            Button(L10n.ui("账户"), systemImage: "person.crop.circle", action: account)
                .accessibilityIdentifier("hiking.home.account")
            Spacer()
            Menu {
                Picker(L10n.ui("显示内容"), selection: $layer) {
                    ForEach(HomeLayer.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
                }
                Picker(L10n.ui("底图"), selection: $satellite) {
                    Text(L10n.ui("标准地图")).tag(false)
                    Text(L10n.ui("卫星地图")).tag(true)
                }
                Button(L10n.ui("显示全部标记"), systemImage: "viewfinder") {
                    launch.interrupt()
                    launch.city = nil
                    launch.opening = .overview
                    UserDefaults.standard.removeObject(forKey: HomeMapLaunch.historyKey)
                    selection = nil
                    area = nil
                    target = nil
                    reset += 1
                }
            } label: { Label(L10n.ui("图层"), systemImage: "square.2.layers.3d") }
        }
        .labelStyle(.iconOnly).font(.title3).buttonStyle(.glass).controlSize(.large)
        .buttonBorderShape(.circle).padding(.horizontal, 16).padding(.top, 8)
    }

    private func header(_ place: HikingDestination?) -> some View {
        HStack {
            Button(L10n.ui("退出现场"), systemImage: "xmark") {
                if live.hasUnsentPhoto { live.confirmingExit = true } else { exit() }
            }.accessibilityIdentifier("home.exitLive")
            Spacer()
            Button { if place != nil { placeDetail = true } } label: {
                VStack(spacing: 0) {
                    Text(place?.name ?? items.first?.title ?? L10n.ui("现场地图")).font(.headline)
                    if live.sharing.request != nil { Text(L10n.ui("正在共享位置")).font(.caption) }
                    else if inCurrentPlace && showPeople && !runtime.offline {
                        Text(live.placePeople.isEmpty ? L10n.ui("暂无位置共享") : L10n.ui("{1} 人共享位置", "\(live.placePeople.count)")).font(.caption)
                    } else { Text(L10n.ui("地点详情")).font(.caption) }
                }.lineLimit(1).padding(.horizontal, 14).frame(minHeight: 44)
                    .glassEffect(.regular.interactive())
            }.buttonStyle(.plain).disabled(place == nil).accessibilityIdentifier("home.livePlace")
            Spacer()
            Menu {
                if place != nil {
                    Button(L10n.ui("队伍"), systemImage: "person.2", action: openTeams)
                        .accessibilityIdentifier("live.teams")
                }
                if place != nil { Button(L10n.ui("地点详情"), systemImage: "mountain.2") { placeDetail = true } }
                if live.sharing.request != nil {
                    Button(L10n.ui("停止共享位置"), systemImage: "location.slash", role: .destructive) { live.sharing.stop() }
                } else if live.room?.capabilities.contains("avatar") == true {
                    Button(L10n.ui("共享我的位置"), systemImage: "location") { shareMinutes = 0; sharingSheet = true }
                }
                if live.room != nil {
                    Toggle(L10n.ui("显示现场人员"), isOn: $showPeople)
                    Toggle(L10n.ui("显示弹幕"), isOn: $live.commentsEnabled)
                }
            } label: { Label(L10n.ui("更多"), systemImage: live.sharing.request == nil ? "ellipsis" : "location.fill") }
        }
        .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).buttonBorderShape(.circle)
        .padding(.horizontal, 14).padding(.top, 6)
    }

    private func bottom(_ place: HikingDestination?) -> some View {
        VStack(spacing: 8) {
            if !live.composing && avatars.selection.isEmpty {
                let route = routesVisibility.visible ? items.first { $0.versionId == selectedID } : nil
                LiveMapRecordingButton(route: route, channel: live.lastPlace.flatMap {
                    live.room?.id == $0.id ? .place($0) : nil
                }, commentsEnabled: live.commentsEnabled)
                    .id(route?.versionId)
                    .padding(.bottom, 8)
            }
            if routesVisibility.visible && !live.composing {
                if failed {
                    Button(L10n.ui("线路未全部加载，轻点重试")) { retry += 1 }.buttonStyle(.glass)
                }
                if loaded == nil && items.isEmpty && !failed && (place?.publishedRouteCount ?? 0) > 0 {
                    ProgressView().padding().glassEffect()
                } else {
                    if let liveStop, liveStop.route.versionId == selectedID, avatars.selection.isEmpty {
                        RouteStopPreview(api: runtime.destinationAPI, stops: liveStop,
                                         pinChanged: { livePhotoPin = $0 }) { showLiveStops(nil) }
                            .frame(maxWidth: 480)
                    }
                    HikingLiveRouteCards(routes: items, selectedID: mapRouteID,
                        onOpen: { routeDetail = $0 }, destination: place)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            if place != nil { chatBar }
        }
        .padding(.bottom, live.composing ? 0 : 8)
        .environment(\.chatImageSession, live.session)
    }

    private func openChat() {
        endEditing()
        live.showingChat = true
    }

    @ViewBuilder private var chatBar: some View {
        if let room = live.room {
            if runtime.connectionDelayed || runtime.offline || live.connectionDelayed {
                Button(L10n.ui("连接中断 · 重试"), systemImage: "wifi.exclamationmark") {
                    runtime.reconnectIfNeeded()
                    reconnect += 1
                }.font(.caption.bold()).buttonStyle(.glass)
            }
            MapMessageBar(room: room, session: live.session, mention: $live.mention,
                          composing: $live.composing, showDanmaku: $live.commentsEnabled, open: openChat)
                .id(room.id)
        } else if runtime.destinationAPI.accountID == nil {
            Button(L10n.ui("登录后参与现场聊天"), action: planning.signIn).buttonStyle(.glass).controlSize(.large)
        } else if let connection {
            Button(connection) { reconnect += 1 }.buttonStyle(.glass).controlSize(.large)
        } else {
            ProgressView(L10n.ui("连接现场…")).controlSize(.small).padding(8).glassEffect()
        }
    }

    private var sharingOptions: some View {
        NavigationStack {
            Form {
                Picker(L10n.ui("共享时间"), selection: $shareMinutes) {
                    Text(L10n.ui("不共享")).tag(0)
                    ForEach([15,30,60], id: \.self) { Text(L10n.ui("共享精确位置 · {1} 分钟", "\($0)")).tag($0) }
                }.pickerStyle(.inline)
                Text(L10n.ui("仅在地点范围内共享精确位置，场外成员也可见。查看详情时继续共享，退出现场或进入后台会停止共享。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle(L10n.ui("共享我的位置")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { sharingSheet = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("完成")) {
                        sharingSheet = false
                        guard shareMinutes > 0, let room = live.room else { return }
                        live.sharing.start()
                        live.sharing.runIfNeeded(room: room, runtime: runtime)
                        stopSharing?.cancel()
                        stopSharing = Task { [sharing = live.sharing, minutes = shareMinutes] in
                            let token = sharing.request
                            do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
                            if sharing.request == token { sharing.stop() }
                        }
                    }
                }
            }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

/// A navigation entry uses the same live map as the home screen, with an exit back to its caller.
struct HikingLiveMapPage: View {
    var destinationID: String? = nil
    var destination: HikingDestination? = nil
    var routes: [HikingPublishedRoute] = []
    var selectRoute: ((HikingPublishedRoute) -> Void)? = nil
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var launch = HomeMapLaunch()
    @State private var resolved: HikingDestination?
    @State private var failed = false
    @State private var retry = 0

    private var placeID: String? { destination?.id ?? destinationID ?? routes.first?.destinationId }

    var body: some View {
        Group {
            if let place = destination ?? resolved {
                map(HomeExploreGroup(place: place, routes: routes))
            } else if placeID == nil {
                map(HomeExploreGroup(place: nil, routes: routes))
            } else {
                VStack {
                    if failed {
                        Button(L10n.ui("加载失败，重试")) { retry += 1 }.buttonStyle(.glass)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    Button(L10n.ui("退出现场"), systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
                        .buttonBorderShape(.circle).padding(.horizontal, 14).padding(.top, 6)
                }
            }
        }
        .tint(HikingHomeColor.ink)
        .toolbar(.hidden, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .task(id: retry) {
            guard destination == nil, resolved == nil, let placeID else { return }
            failed = false
            do {
                let place = try await runtime.destinationAPI.destination(placeID)
                try Task.checkCancellation()
                resolved = place
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func map(_ group: HomeExploreGroup) -> some View {
        HikingHomeMap(preview: nil, groups: [], launch: launch, region: "", loading: false,
                      layer: .constant(.mixed), area: .constant(nil), selection: .constant(nil),
                      account: {}, controlsInset: 0, locationTarget: nil,
                      liveGroup: .constant(group), requestedPlace: .constant(nil),
                      selectRoute: selectRoute, standaloneExit: { dismiss() })
    }
}

/// The map extends under the drawer. Only the uncovered part hosts the chooser.
struct HomeMapChoiceMenu: View {
    let choices: [HomeExploreGroup]
    let dismiss: () -> Void
    let select: (HomeExploreGroup) -> Void
    @Environment(\.homeMapVisibleHeight) private var visibleHeight

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ZStack {
                Color.black.opacity(0.12)
                    .contentShape(.rect)
                    .onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)
                if height >= 96 {
                    ViewThatFits(in: .vertical) {
                        rows.fixedSize(horizontal: false, vertical: true)
                        ScrollView { rows }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                    .padding(14)
                    .frame(width: min(310, max(0, proxy.size.width - 32)))
                    .glassEffect(.regular, in: .rect(cornerRadius: 32))
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(L10n.ui("选择地点或线路"))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape, dismiss)
                }
            }
            .frame(width: proxy.size.width, height: height)
            .onChange(of: height < 96, initial: true) { _, obscured in
                if obscured { dismiss() }
            }
        }
        .frame(height: visibleHeight)
    }

    private var rows: some View {
        VStack(spacing: 8) {
            ForEach(choices) { entry in
                Button {
                    dismiss()
                    select(entry)
                } label: {
                    Text(entry.place?.name ?? entry.routes.first?.title ?? entry.label)
                        .font(.body.weight(.medium))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
            }
        }
    }
}
