import MapKit
import SwiftUI

struct HikingHomeMapLocation {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

/// Only the initial route preview may yield to an incoming live location.
enum HomePlaceMode {
    case preview, routes, live

    var showsRoutes: Bool { self != .live }

    func shouldEnterLive(people: [LivePerson], now: Date) -> Bool {
        self == .preview && people.contains { !$0.isMine && $0.expiresAt > now }
    }
}

struct HikingHomeMap: View {
    var search: HomeSearchSession? = nil
    let preview: HomeBrowsePreview?
    let groups: [HomeExploreGroup]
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
    let selectRoute: (HikingPublishedRoute) -> Void

    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var avatars = LiveAvatarLayer(load: { await AvatarImages.load($0.author.avatarUrl) })
    @State private var live = RecordingLiveSession()
    @State private var choices: [HomeExploreGroup] = []
    @State private var reset = 0
    @State private var satellite = false
    @State private var locating = false
    @State private var locationFailed = false
    @State private var target: HikingHomeMapLocation?
    @State private var selectedID: String?
    @State private var placeMode = HomePlaceMode.preview
    private var routeMode: Bool { placeMode.showsRoutes }
    @State private var showPeople = true
    @State private var loaded: [HikingPublishedRoute]?
    @State private var failed = false
    @State private var retry = 0
    @State private var connection: String?
    @State private var reconnect = 0
    @State private var placeDetail = false
    @State private var routeDetail: HikingPublishedRoute?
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
            if place != nil && routeMode { placeMode = .routes }
            selectedID = id
        })
    }

    private var shouldEnterLive: Bool {
        guard placeMode == .preview, let place, showPeople, !runtime.offline,
              live.room?.destinationId?.caseInsensitiveCompare(place.id) == .orderedSame else { return false }
        return placeMode.shouldEnterLive(people: live.people, now: live.locationTime)
    }

    private var browse: HomeMapBrowse {
        HomeMapBrowse(groups: search?.groups ?? groups, focus: liveGroup?.id ?? mapPreview?.focusID, live: place != nil,
                      satellite: satellite, location: target, reset: reset, select: enter,
                      choose: { choices = $0 }, updateArea: { area = $0 }, closePreview: { selection = mapPreview?.parentID },
                      opening: launch.opening, loading: loading, bottom: controlsInset, region: region,
                      interrupt: { launch.interrupt() }, search: search, preview: mapPreview,
                      focusRoute: { selection = $0 })
    }

    var body: some View {
        canvas
            .overlay(alignment: .top) {
                if let place { header(place).transition(.opacity) }
                else if let search {
                    if !search.term.isEmpty {
                        HStack {
                            if let visibleArea = search.pendingArea {
                                Button("搜索此区域", systemImage: "magnifyingglass") {
                                    if let rect = visibleArea(controlsInset) { search.setArea(rect) }
                                }
                            }
                            if search.area != nil {
                                Button("清除范围", systemImage: "xmark.circle") { search.setArea(nil) }
                            }
                        }
                        .buttonStyle(.glass).controlSize(.regular).padding(.top, 10)
                    }
                } else { exploreHeader }
            }
            .overlay(alignment: .bottom) {
                if let place {
                    bottom(place)
                        .liveComposerVisibility(hidden: !avatars.selection.isEmpty)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if selection == nil && search == nil {
                    HStack {
                        Spacer()
                        Button("定位到我", systemImage: "location") { launch.interrupt(); locating = true }
                            .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).buttonBorderShape(.circle)
                            .disabled(locating)
                    }.padding(.trailing, 16).padding(.bottom, controlsInset + 12)
                }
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
            .onChange(of: search?.frameID) { choices = [] }
            .onChange(of: layer) { choices = [] }
            .alert("暂时无法定位", isPresented: $locationFailed) {
                if CLLocationManager().authorizationStatus == .denied {
                    Button("打开设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } else {
                    Button("重试") { locating = true }
                }
                Button("继续浏览", role: .cancel) {}
            } message: {
                Text("请检查定位权限和信号。你也可以手动选择地区。")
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
            .modifier(HomeLiveHost(live: live, place: place, routes: items, selectRoute: selectRoute,
                                   directTarget: $directTarget, connection: $connection,
                                   reconnect: reconnect, showPeople: showPeople,
                                   viewingDetail: { placeDetail || routeDetail != nil }, exit: exit))
            .onChange(of: place?.id) { old, new in
                guard let old, old != new else { return }
                avatars.dismiss()
                if live.lastPlace?.destinationId.caseInsensitiveCompare(old) == .orderedSame { live.leave() }
            }
            .onChange(of: runtime.destinationAPI.accountID) { avatars.dismiss() }
            .onChange(of: shouldEnterLive) { _, ready in
                guard ready, placeMode == .preview else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                    placeMode = .live
                }
            }
            .navigationDestination(isPresented: $placeDetail) {
                if let place {
                    HikingDestinationDetailView(api: runtime.destinationAPI, initial: place, selectRoute: selectRoute)
                        .environment(\.homeLiveReturn, HomeLiveReturn(placeID: place.id) { route in
                            if let route, items.contains(where: { $0.versionId == route.versionId }) {
                                selectedID = route.versionId
                                placeMode = .routes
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

    private var canvas: some View {
        HikingLiveMapCanvas(layer: avatars, people: showPeople && !runtime.offline ? live.people : [],
                            destination: place ?? mapPreview?.group.place, routes: items, areas: [], places: live.room?.places ?? [],
                            now: live.locationTime, selectedID: mapRouteID,
                            routeMode: Binding(get: { routeMode }, set: { placeMode = $0 ? .routes : .live }),
                            showPeople: $showPeople, showDanmaku: $live.commentsEnabled,
                            onProfile: { live.member = $0 },
                            live: live.room != nil, home: browse)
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
        if let search { search.select(group); return }
        guard place == nil else { return }
        guard group.place != nil else { selection = group.target; return }
        selection = nil
        loaded = nil
        failed = false
        connection = nil
        placeMode = .preview
        showPeople = true
        selectedID = group.routes.count == 1 && group.place?.publishedRouteCount == 1 ? group.routes.first?.versionId : nil
        liveGroup = group
    }

    private func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func exit() {
        endEditing()
        stopSharing?.cancel()
        avatars.dismiss()
        live.leave()
        liveGroup = nil
        selectedID = nil
        loaded = nil
    }

    private var exploreHeader: some View {
        HStack {
            Button("账户", systemImage: "person.crop.circle", action: account)
                .accessibilityIdentifier("hiking.home.account")
            Spacer()
            Menu {
                Picker("显示内容", selection: $layer) {
                    ForEach(HomeLayer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("底图", selection: $satellite) {
                    Text("标准地图").tag(false)
                    Text("卫星地图").tag(true)
                }
                Button("显示全部标记", systemImage: "viewfinder") {
                    launch.interrupt()
                    launch.city = nil
                    UserDefaults.standard.removeObject(forKey: HomeMapLaunch.historyKey)
                    selection = nil
                    area = nil
                    target = nil
                    reset += 1
                }
            } label: { Label("图层", systemImage: "square.2.layers.3d") }
        }
        .labelStyle(.iconOnly).font(.title3).buttonStyle(.glass).controlSize(.large)
        .buttonBorderShape(.circle).padding(.horizontal, 16).padding(.top, 8)
    }

    private func header(_ place: HikingDestination) -> some View {
        HStack {
            Button("退出现场", systemImage: "xmark") {
                if live.hasUnsentPhoto { live.confirmingExit = true } else { exit() }
            }.accessibilityIdentifier("home.exitLive")
            Spacer()
            Button { placeDetail = true } label: {
                VStack(spacing: 0) {
                    Text(place.name).font(.headline)
                    if live.sharing.request != nil { Text("正在共享位置").font(.caption) }
                    else if !routeMode && live.room != nil && showPeople && !runtime.offline {
                        Text(live.people.isEmpty ? "暂无位置共享" : "\(live.people.count) 人共享位置").font(.caption)
                    } else { Text("地点详情").font(.caption) }
                }.lineLimit(1).padding(.horizontal, 14).frame(minHeight: 44)
                    .glassEffect(.regular.interactive())
            }.buttonStyle(.plain).accessibilityIdentifier("home.livePlace")
            Spacer()
            Menu {
                Button("地点详情", systemImage: "mountain.2") { placeDetail = true }
                if live.sharing.request != nil {
                    Button("停止共享位置", systemImage: "location.slash", role: .destructive) { live.sharing.stop() }
                } else if !routeMode && live.room?.capabilities.contains("avatar") == true {
                    Button("共享我的位置", systemImage: "location") { shareMinutes = 0; sharingSheet = true }
                }
                if !routeMode && live.room != nil {
                    Toggle("显示现场头像", isOn: $showPeople)
                    Toggle("显示弹幕", isOn: $live.commentsEnabled)
                }
            } label: { Label("更多", systemImage: live.sharing.request == nil ? "ellipsis" : "location.fill") }
        }
        .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).buttonBorderShape(.circle)
        .padding(.horizontal, 14).padding(.top, 6)
    }

    private func bottom(_ place: HikingDestination) -> some View {
        VStack(spacing: 8) {
            if !routeMode, let room = live.room {
                LiveMapComments(enabled: live.commentsEnabled, composing: live.composing,
                                open: openChat, session: live.session, inspect: { live.member = $0 })
                    .id(room.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if routeMode {
                if failed {
                    Button("线路未全部加载，轻点重试") { retry += 1 }.buttonStyle(.glass)
                }
                if loaded == nil && items.isEmpty && !failed && place.publishedRouteCount > 0 {
                    ProgressView().padding().glassEffect()
                } else {
                    HikingLiveRouteCards(routes: items, selectedID: mapRouteID,
                        onOpen: { placeMode = .routes; routeDetail = $0 }, destination: place)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            VStack(spacing: 8) { chatBar }.liveComposerVisibility(hidden: routeMode)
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
            if !runtime.connected || live.connectionDelayed {
                Button("连接中断 · 重试", systemImage: "wifi.exclamationmark") {
                    runtime.reconnectIfNeeded()
                    reconnect += 1
                }.font(.caption.bold()).buttonStyle(.glass)
            }
            let controls = LiveMapChatControls(showDanmaku: $live.commentsEnabled, composing: $live.composing,
                                               roomID: room.id, open: openChat)
            if room.chatAllowsSend && !runtime.offline {
                ChatComposer(room: room, sharing: live.sharing, reply: Binding(get: { live.session.draftReply }, set: { live.session.draftReply = $0 }),
                             mention: $live.mention, mapControls: controls) { live.composing = false }
            } else {
                HStack {
                    Text(runtime.offline ? "连接后可发送消息" : room.chatRestriction)
                        .frame(maxWidth: .infinity, minHeight: 44).glassEffect()
                    controls
                }.padding(.horizontal)
            }
        } else if runtime.destinationAPI.accountID == nil {
            Button("登录后参与现场聊天", action: planning.signIn).buttonStyle(.glass).controlSize(.large)
        } else if let connection {
            Button(connection) { reconnect += 1 }.buttonStyle(.glass).controlSize(.large)
        } else {
            ProgressView("连接现场…").controlSize(.small).padding(8).glassEffect()
        }
    }

    private var sharingOptions: some View {
        NavigationStack {
            Form {
                Picker("共享时间", selection: $shareMinutes) {
                    Text("不共享").tag(0)
                    ForEach([15,30,60], id: \.self) { Text("共享精确位置 · \($0) 分钟").tag($0) }
                }.pickerStyle(.inline)
                Text("仅在地点范围内共享精确位置，场外成员也可见。查看详情时继续共享，退出现场或进入后台会停止共享。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("共享我的位置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { sharingSheet = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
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
                    .accessibilityLabel("选择地点或线路")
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
