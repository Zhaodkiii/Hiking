import MapKit
import SwiftUI

extension EnvironmentValues {
    @Entry var openOutingChat: ((ChatRoom, OutingPerson) -> Void)? = nil
}

struct HikingLiveMapCanvas: View {
    @Environment(\.openOutingChat) private var openChat
    @State private var pendingChat: (ChatRoom, OutingPerson)?
    @ObservedObject var layer: LiveAvatarLayer
    let people: [LivePerson]
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let areas: [ChatArea]
    let places: [ChatPlace]
    let now: Date
    @Binding var selectedID: String?
    @Binding var routeMode: Bool
    @Binding var showPeople: Bool
    @Binding var showDanmaku: Bool
    let onMention: (String) -> Void
    let onProfile: (ChatAuthor) -> Void
    var live = true
    var sharing: ChatPublicShare?
    var home: HomeMapBrowse? = nil
    // The place endpoint includes full geometry, while explore returns sampled paths.
    var hasFullVersions = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode = HikingLiveMapMode.terrain
    private var showTracks: Bool { home?.live == false || routeMode }
    @State private var showLayers = false
    @State private var locating = false
    @State private var location: CLLocation?
    @State private var locationError = false
    @State private var pendingProfile: ChatAuthor?
    @State private var pendingMention: String?
    @State private var recenter = 0
    @Environment(ChatRuntime.self) private var runtime
    @State private var details: [LiveRouteDetail] = []
    @State private var failedVersion: String?
    @State private var retry = 0

    private var focus: HikingPublishedRoute? {
        guard showTracks else { return nil }
        return LiveRouteDetail.focus(in: routes, selectedID: selectedID, standalone: home?.live == false)
    }

    private struct DetailRequest: Equatable {
        let versionID: String?
        let retry: Int
        let full: Bool
    }

    var body: some View {
        let route = focus
        let detail = details.first { $0.versionID == route?.versionId }
        HikingLiveMapSurface(layer: layer, people: people, destination: destination, routes: routes,
                             areas: showPeople ? areas : [], places: places, now: now,
                             selectedID: $selectedID, showTracks: showTracks,
                             mode: mode, location: location, recenter: recenter, reduceMotion: reduceMotion, home: home,
                             detail: detail)
            .ignoresSafeArea(.container)
            .overlay(alignment: .topTrailing) {
                if home?.live != false { controls.padding(.top, home == nil ? 0 : 52) }
            }
            .task(id: DetailRequest(versionID: route?.versionId, retry: retry, full: hasFullVersions)) {
                failedVersion = nil
                guard let route, detail == nil else { return }
                do {
                    let result: LiveRouteDetail
                    if hasFullVersions, route.geometry != nil {
                        result = try await LiveRouteDetail.prepare(route, for: route)
                    } else {
                        result = try await LiveRouteDetail.load(route, api: runtime.destinationAPI)
                    }
                    try Task.checkCancellation()
                    details = [result] + details.prefix(2)
                } catch {
                    if !Task.isCancelled { failedVersion = route.versionId }
                }
            }
            .onChange(of: home?.live) {
                location = nil
                mode = home?.satellite == true ? .satellite : .terrain
            }
            .sheet(isPresented: $showLayers) { layerSheet }
            .sheet(isPresented: $locationError) { locationSheet }
            .sheet(isPresented: Binding(get: { !layer.selection.isEmpty }, set: { if !$0 { layer.dismiss() } }),
                   onDismiss: {
                if let pendingChat { openChat?(pendingChat.0, pendingChat.1) }
                pendingChat = nil
                if let pendingProfile { onProfile(pendingProfile) }
                if let pendingMention { onMention(pendingMention) }
                pendingMention = nil
                pendingProfile = nil
            }) {
                HikingLivePeoplePanel(layer: layer, profile: { person in
                    pendingProfile = person.author
                    layer.dismiss()
                }, mention: { person in
                    pendingMention = person.name
                    layer.dismiss()
                }, onDirect: { pendingChat = ($0, $1) })
            }
            .task(id: locating) {
                guard locating else { return }
                defer { locating = false }
                do {
                    let fix = try await ChatLocationProbe().sample()
                    if !Task.isCancelled { location = fix }
                } catch {
                    if !Task.isCancelled { locationError = true }
                }
            }
            .onChange(of: routes.map(\.versionId)) {
                if let selectedID, !routes.contains(where: { $0.versionId == selectedID }) {
                    self.selectedID = nil
                }
            }
    }

    private var controls: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 10) {
                if let sharing, !routeMode || sharing.request != nil {
                    HikingLiveSharing(sharing: sharing).frame(maxWidth: 212)
                }
                if routeMode, selectedID != nil {
                    Button {
                        selectedID = nil
                    } label: {
                        Label("全部线路", systemImage: "list.bullet")
                            .font(.subheadline.bold()).padding(.horizontal, 14).frame(minHeight: 44)
                    }
                    .glassEffect(.regular.interactive())
                    .accessibilityIdentifier("live.resetRoute")
                    if let id = focus?.versionId, !details.contains(where: { $0.versionID == id }) {
                        if failedVersion == id {
                            Button("当前为简图，重试") { retry += 1 }
                                .font(.caption.bold()).buttonStyle(.glass)
                                .accessibilityIdentifier("live.retryTrack")
                        } else {
                            Label("正在加载完整轨迹", systemImage: "arrow.down.circle")
                                .font(.caption).padding(8).glassEffect().allowsHitTesting(false)
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            VStack(spacing: 12) {
                VStack(spacing: 0) {
                    control("地图图层", icon: "square.3.layers.3d", id: "layers") { showLayers = true }
                    Divider().frame(width: 30)
                    Button { locating = true } label: {
                        Group {
                            if locating { ProgressView() }
                            else { Image(systemName: "location").font(.title3) }
                        }.frame(width: 46, height: 46).contentShape(Rectangle())
                    }
                    .disabled(locating).accessibilityLabel("定位到我").accessibilityIdentifier("live.locate")
                }.glassEffect(.regular, in: .capsule)
                if live || home?.live == true {
                    control(routeMode ? "切换到现场" : "切换到线路",
                            icon: routeMode ? "person.2" : "point.bottomleft.forward.to.point.topright.scurvepath",
                            id: "switchMode") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { routeMode.toggle() }
                    }
                    .foregroundStyle(.white)
                    .background(Color(red: 0.015, green: 0.34, blue: 0.17), in: Circle())
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
                    .accessibilityValue(routeMode ? "线路模式" : "现场模式")
                }
                if location != nil {
                    control(routeMode ? "回到线路" : "回到地点", icon: "scope", id: "recenter") {
                        location = nil
                        recenter += 1
                    }.glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.top, 16)
    }

    private func control(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3.weight(.medium))
                .frame(width: 46, height: 46).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("live.\(id)")
    }

    private var layerSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    HStack(spacing: 12) {
                        ForEach(HikingLiveMapMode.allCases, id: \.self) { item in
                            Button { mode = item } label: {
                                VStack(spacing: 6) {
                                    HikingMapLayerTile(center: destination?.center, mapType: item.type,
                                                       label: item.rawValue, symbol: item.icon)
                                        .overlay {
                                            if mode == item {
                                                RoundedRectangle(cornerRadius: 10).stroke(Color.outingGreen, lineWidth: 2.5)
                                            }
                                        }
                                    Image(systemName: mode == item ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(mode == item ? Color.outingGreen : .secondary)
                                }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.rawValue)
                            .accessibilityAddTraits(mode == item ? .isSelected : [])
                            .accessibilityIdentifier("live.layer.\(item.rawValue)")
                        }
                    }
                    if live && !routeMode {
                        VStack(spacing: 10) {
                            Toggle("现场头像", systemImage: "person.2", isOn: $showPeople)
                            Divider()
                            Toggle("显示弹幕", systemImage: "text.bubble", isOn: $showDanmaku)
                        }.padding().background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 18))
                    }
                    Button("完成") { showLayers = false }.buttonStyle(OutingButton())
                }.padding(.horizontal, 20).padding(.vertical, 12)
            }
            .navigationTitle("地图图层").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark", role: .close) { showLayers = false }
                }
            }
        }
        .tint(Color.outingGreen)
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(462), .large])
    }

    private var locationSheet: some View {
        let denied = [.denied, .restricted].contains(CLLocationManager().authorizationStatus)
        return VStack(spacing: 12) {
            Label(denied ? "定位未开启" : "暂时无法定位", systemImage: "location.slash")
                .font(.title2.bold())
            Text("仍可浏览线路和聊天").foregroundStyle(.secondary)
            Button(denied ? "打开设置" : "重新定位") {
                locationError = false
                if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                } else { locating = true }
            }.buttonStyle(OutingButton())
            Button("继续浏览") { locationError = false }.buttonStyle(OutingButton(secondary: true))
        }.padding().presentationDetents([.height(254), .large]).presentationDragIndicator(.visible)
    }
}

enum HikingLiveMapMode: String, CaseIterable {
    case terrain = "地形", satellite = "卫星", tilted = "3D"

    var type: MKMapType {
        switch self {
        case .terrain: .standard
        case .satellite: .satellite
        case .tilted: .hybrid
        }
    }

    var icon: String {
        switch self {
        case .terrain: "map"
        case .satellite: "globe.asia.australia"
        case .tilted: "view.3d"
        }
    }
}
