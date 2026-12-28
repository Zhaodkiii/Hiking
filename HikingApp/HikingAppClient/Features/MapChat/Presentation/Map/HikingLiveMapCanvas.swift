import MapKit
import SwiftUI

extension EnvironmentValues {
    @Entry var openOutingChat: ((ChatRoom, OutingPerson) -> Void)? = nil
}

struct HikingLiveMapCanvas: View {
    @Environment(\.openOutingChat) private var openChat
    @ObservedObject var layer: LiveAvatarLayer
    let people: [LivePerson]
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let areas: [ChatArea]
    let places: [ChatPlace]
    let now: Date
    @Binding var selectedID: String?
    @Binding var showRoutes: Bool
    @Binding var showPeople: Bool
    @Binding var showDanmaku: Bool
    let onProfile: (ChatAuthor) -> Void
    var live = true
    var sharing: ChatPublicShare?
    var home: HomeMapBrowse? = nil
    var comments: AnyView?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode = HikingLiveMapMode.terrain
    private var showTracks: Bool { home?.live == false || showRoutes }
    @State private var showLayers = false
    @State private var locating = false
    @State private var location: CLLocation?
    @State private var locationError = false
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
    }

    var body: some View {
        let route = focus
        let detail = details.first { $0.versionID == route?.versionId }
        HikingLiveMapSurface(layer: layer, people: people, destination: destination, routes: routes,
                             areas: showPeople ? areas : [], places: places, now: now,
                             selectedID: $selectedID, showTracks: showTracks,
                             mode: mode, location: location, recenter: recenter, reduceMotion: reduceMotion, home: home,
                             detail: detail, boundaryAPI: runtime.destinationAPI)
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                if home?.live != false { controls.padding(.top, home == nil ? 0 : 52) }
            }
            .task(id: DetailRequest(versionID: route?.versionId, retry: retry)) {
                failedVersion = nil
                guard let route, detail == nil else { return }
                do {
                    // Let a swipe across several cards settle before requesting a file.
                    try await Task.sleep(for: .milliseconds(120))
                    let result = try await LiveRouteDetail.load(route, api: runtime.destinationAPI)
                    try Task.checkCancellation()
                    details = [result] + details.prefix(2)
                } catch {
                    if !Task.isCancelled { failedVersion = route.versionId }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .hikingPreviewNetworkRestored)) { _ in
                if let failedVersion, failedVersion == route?.versionId { retry += 1 }
            }
            .onChange(of: home?.live) {
                location = nil
                mode = home?.satellite == true ? .satellite : .terrain
            }
            .sheet(isPresented: $showLayers) { layerSheet }
            .sheet(isPresented: $locationError) { locationSheet }
            .overlay(alignment: .bottom) {
                HikingLivePeoplePanel(layer: layer, profile: { onProfile($0.author) },
                                      onDirect: { openChat?($0, $1) })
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
                if let sharing {
                    HikingLiveSharing(sharing: sharing).frame(maxWidth: 212)
                }
                if let id = focus?.versionId, failedVersion == id {
                    Button(L10n.ui("当前为简图，重试")) { retry += 1 }
                        .font(.caption.bold()).buttonStyle(.glass)
                        .accessibilityIdentifier("live.retryTrack")
                }
                comments
            }
            Spacer(minLength: 4)
            VStack(spacing: 12) {
                VStack(spacing: 0) {
                    control(L10n.ui("地图图层"), icon: "square.3.layers.3d", id: "layers") { showLayers = true }
                    Divider().frame(width: 30)
                    Button { locating = true } label: {
                        Group {
                            if locating { ProgressView() }
                            else { Image(systemName: "location").font(.title3) }
                        }.frame(width: 46, height: 46).contentShape(Rectangle())
                    }
                    .disabled(locating).accessibilityLabel(L10n.ui("定位到我")).accessibilityIdentifier("live.locate")
                }.glassEffect(.regular, in: .capsule)
                if live || home?.live == true {
                    control(showRoutes ? L10n.ui("隐藏线路") : L10n.ui("显示线路"),
                            icon: showRoutes ? "eye.slash" : "point.bottomleft.forward.to.point.topright.scurvepath",
                            id: "toggleRoutes") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showRoutes.toggle() }
                    }
                    .foregroundStyle(.white)
                    .background(Color(red: 0.015, green: 0.34, blue: 0.17), in: Circle())
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
                }
                if location != nil {
                    control(showRoutes ? L10n.ui("回到线路") : L10n.ui("回到地点"), icon: "scope", id: "recenter") {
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
                                                       label: L10n.ui(item.rawValue), symbol: item.icon)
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
                            .accessibilityLabel(L10n.ui(item.rawValue))
                            .accessibilityAddTraits(mode == item ? .isSelected : [])
                            .accessibilityIdentifier("live.layer.\(item.rawValue)")
                        }
                    }
                    if live {
                        VStack(spacing: 10) {
                            Toggle(L10n.ui("现场头像"), systemImage: "person.2", isOn: $showPeople)
                            Divider()
                            Toggle(L10n.ui("显示弹幕"), systemImage: "text.bubble", isOn: $showDanmaku)
                        }.padding().background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 18))
                    }
                    Button(L10n.ui("完成")) { showLayers = false }.buttonStyle(OutingButton())
                }.padding(.horizontal, 20).padding(.vertical, 12)
            }
            .navigationTitle(L10n.ui("地图图层")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.ui("关闭"), systemImage: "xmark", role: .close) { showLayers = false }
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
            Label(denied ? L10n.ui("定位未开启") : L10n.ui("暂时无法定位"), systemImage: "location.slash")
                .font(.title2.bold())
            Text(L10n.ui("仍可浏览线路和聊天")).foregroundStyle(.secondary)
            Button(denied ? L10n.ui("打开设置") : L10n.ui("重新定位")) {
                locationError = false
                if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                } else { locating = true }
            }.buttonStyle(OutingButton())
            Button(L10n.ui("继续浏览")) { locationError = false }.buttonStyle(OutingButton(secondary: true))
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
