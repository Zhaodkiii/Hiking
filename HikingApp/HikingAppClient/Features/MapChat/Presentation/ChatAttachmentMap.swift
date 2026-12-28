import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// Coarse public-room previews and private team positions use different APIs and consent scopes.
struct ChatAttachmentMap: View {
    let room: ChatRoom
    let attach: (ChatPresenceInput, ChatLocPreview) -> Void
    let finish: () -> Void
    var mention: ((ChatPlace) -> Void)? = nil

    var body: some View {
        if room.type == "team" {
            ChatTeamLocationView(room: room, onSend: finish, embedded: true)
        } else if room.type == "destination" {
            ChatAreaAttachment(room: room, attach: attach, mention: mention)
        } else {
            ContentUnavailableView(L10n.ui("当前会话不支持位置共享"), systemImage: "location.slash")
        }
    }
}

extension ChatPoint {
    // Geometry, live GPS and manual pins use the same wire datum.
    static func selected(onMap coordinate: CLLocationCoordinate2D) -> Self {
        let point = HikingCoordinates.fromMap(coordinate)
        return Self(lon: point.longitude, lat: point.latitude)
    }

    var mapCoordinate: CLLocationCoordinate2D {
        HikingCoordinates.mapPoint(.init(latitude: lat, longitude: lon))
    }
}

enum ChatAttachmentLocation {
    static func allowsPreview(_ room: ChatRoom, current: ChatRoom?) -> Bool {
        guard let current, current.id == room.id, current.type == "destination", current.chatAllowsSend,
              current.visibilityRevision == room.visibilityRevision, current.capabilities.contains("presence"),
              current.destinationId != nil, current.destinationId == room.destinationId,
              current.boundaryRevision != nil, current.boundaryRevision == room.boundaryRevision else { return false }
        return true
    }

    static func sample(_ fix: CLLocation, geometry: HikingGeometry, revision: Int, now: Date = Date()) throws
        -> (ChatPresenceInput, ChatPreviewLocationBody) {
        guard CLLocationCoordinate2DIsValid(fix.coordinate), fix.horizontalAccuracy > 0,
              fix.horizontalAccuracy <= 100, (-8...8).contains(fix.timestamp.timeIntervalSince(now)) else {
            throw ChatMapError.location
        }
        let identity = ChatMapGeometry.identity(fix, geometry: geometry)
        guard identity == "onsite" else { throw identity == "offsite" ? ChatMapError.outside : ChatMapError.location }
        let stamp = fix.timestamp.ISO8601Format()
        let input = ChatPresenceInput(identity: identity, boundaryRevision: revision, sampledAt: stamp, consentVersion: 1)
        let body = ChatPreviewLocationBody(areaKey: ChatMapGeometry.cell(fix.coordinate, anonymous: false),
            sampledAt: stamp, boundaryRevision: revision, accuracyBand: fix.horizontalAccuracy <= 50 ? "good" : "medium")
        return (input, body)
    }

    static func problem(_ error: Error) -> String {
        switch error {
        case let error as ChatMapError: return error.localizedDescription
        case DestinationAPIError.http(_, "OUTSIDE_BOUNDARY"): return L10n.ui("当前位置不在地点范围内，可以改选公开地点。")
        case DestinationAPIError.http(_, "STALE_SAMPLE"), DestinationAPIError.http(_, "LOW_ACCURACY"):
            return L10n.ui("定位已过期或不够准确，请重新定位。")
        case DestinationAPIError.http(_, "BOUNDARY_CHANGED"): return L10n.ui("地点范围已更新，请重新进入会话。")
        case DestinationAPIError.http(429, _): return L10n.ui("操作太频繁，请稍后再试。")
        case DestinationAPIError.http(let status, _) where [401,403,404,409,410].contains(status):
            return L10n.ui("位置共享权限或会话状态已变化，请重新进入会话。")
        case let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost:
            return L10n.ui("当前网络不可用，请连接网络后重试。")
        case let error as URLError where error.code == .timedOut: return L10n.ui("网络响应较慢，请稍后重试。")
        default: return L10n.ui("暂时无法获取位置服务，请稍后重试。")
        }
    }
}

struct ChatLocationAction: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.body.bold()).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(color, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }.padding(.horizontal, 16).frame(minHeight: 54).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct ChatAreaAttachment: View {
    let room: ChatRoom
    let attach: (ChatPresenceInput, ChatLocPreview) -> Void
    let mention: ((ChatPlace) -> Void)?
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var center: CLLocationCoordinate2D?
    @State private var geometry: HikingGeometry?
    @State private var fit = UUID()
    @State private var tiles = ChatBaseMapLoad()
    @State private var loading = true
    @State private var locating = false
    @State private var retry = 0
    @State private var problem: String?
    @State private var denied = false
    @State private var result: (ChatPresenceInput, ChatLocPreview)?

    private var available: Bool { ChatAttachmentLocation.allowsPreview(room, current: runtime.activeRoom) }
    private var places: [ChatPlace] {
        guard let active = runtime.activeRoom, active.id == room.id, active.chatAllowsSend else { return [] }
        return active.places ?? []
    }
    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let geometry {
                    let attempt = tiles.attempt
                    HikingDestinationMap(boundary: geometry, center: center, fitRequest: fit,
                        centerTitle: room.title,
                        pins: places.map { .init(title: $0.name, latitude: $0.point.lat, longitude: $0.point.lon) },
                        onBaseMapRendered: { ready in tiles.report(ready, attempt: attempt) })
                        .id(attempt)
                        .task(id: attempt) {
                            do { try await Task.sleep(for: .seconds(3)) } catch { return }
                            tiles.timeout(attempt: attempt)
                        }
                } else {
                    ZStack {
                        Color(uiColor: .secondarySystemGroupedBackground)
                        Image(systemName: "map").font(.largeTitle).foregroundStyle(.tertiary)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if geometry != nil {
                    Button { fit = UUID() } label: {
                        Image(systemName: "scope").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel(L10n.ui("查看完整地点范围")).padding(10)
                }
            }
            .overlay(alignment: .topLeading) {
                if tiles.retryable && geometry != nil {
                    Button { tiles = ChatBaseMapLoad() } label: {
                        Label(L10n.ui("底图未加载完整 · 重试"), systemImage: "arrow.clockwise")
                            .font(.caption).padding(.horizontal, 12).frame(minHeight: 44)
                            .background(.regularMaterial, in: Capsule())
                    }.padding(8).accessibilityIdentifier("chat.attachment.area.reloadMap")
                } else if runtime.transportOffline {
                    Label(L10n.ui("当前离线"), systemImage: "wifi.slash").font(.caption).padding(8)
                        .background(.regularMaterial, in: Capsule()).padding(10)
                }
            }
            .frame(minHeight: 80)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    controls
                    if let mention, !places.isEmpty {
                        Divider().padding(.leading, 64)
                        Menu {
                            ForEach(places) { place in
                                Button(place.name) {
                                    guard let fresh = self.places.first(where: { $0.id == place.id }) else { return }
                                    mention(fresh)
                                }
                            }
                        } label: {
                            Label(L10n.ui("提到公开地点"), systemImage: "mappin.and.ellipse")
                                .font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20).frame(minHeight: 44)
                        }
                    }
                }.padding(.vertical, 8)
            }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: places.isEmpty || mention == nil ? 102 : 150)
        }
        .task(id: retry) { await load() }
        .task(id: locating) { if locating { await locate() } }
        .onChange(of: phase) { _, state in
            if state == .background { clear() }
            if state == .active { updateAuthorization() }
        }
        .onChange(of: available) { _, allowed in
            if !allowed { clear(); geometry = nil; center = nil }
            else { retry += 1 }
        }
        .onDisappear { clear() }
    }

    @ViewBuilder private var controls: some View {
        if !available {
            Label(L10n.ui("此地点尚未开放大致位置共享"), systemImage: "location.slash")
                .font(.subheadline).foregroundStyle(.secondary).padding()
        } else if loading || locating {
            HStack {
                ProgressView()
                Text(loading ? L10n.ui("正在读取地点范围…") : L10n.ui("正在确认所在范围…")).font(.subheadline)
                Spacer()
                if locating { Button(L10n.ui("取消")) { clear() } }
            }.padding()
        } else if denied {
            ChatLocationAction(icon: "location.slash.fill", color: .orange, title: L10n.ui("打开定位权限"),
                                 subtitle: L10n.ui("请允许使用期间定位，或改用公开地点。")) {
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            }
        } else if let problem {
            ChatLocationAction(icon: "arrow.clockwise", color: .blue, title: L10n.ui("重新尝试"), subtitle: problem) {
                if geometry == nil { retry += 1 } else { locating = true }
            }
        } else if let (presence, preview) = result, let expiry = ChatDate.parse(preview.expiresAt) {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let valid = tick.date < expiry
                ChatLocationAction(icon: "location.fill", color: .blue,
                    title: valid ? L10n.ui("将「") + preview.label + L10n.ui("」加入草稿") : L10n.ui("位置已过期，重新定位"),
                    subtitle: L10n.ui("群成员只会看到区域名称，确认发消息后才分享。")) {
                    guard available, phase == .active else { return }
                    if Date() < expiry { attach(presence, preview) } else { locating = true }
                }
            }
        } else {
            ChatLocationAction(icon: "location.fill", color: .blue, title: L10n.ui("预览我的大致位置"),
                subtitle: L10n.ui("仅提交所在网格，不发送精确坐标。地图标注为公开地点。")) { locating = true }
                .accessibilityIdentifier("chat.attachment.area.preview")
        }
    }

    private func clear() { locating = false; result = nil }
    private func updateAuthorization() {
        let status = CLLocationManager().authorizationStatus
        denied = status == .denied || status == .restricted
        if denied { clear() }
    }

    private func load() async {
        guard available, let id = room.destinationId else { loading = false; return }
        loading = true; problem = nil
        updateAuthorization()
        defer { if !Task.isCancelled { loading = false } }
        do {
            // Share the catalog's in-flight request and cached public boundary. A manual
            // refresh must bypass the normal TTL if the room has a newer revision.
            let intent: HikingDiscoveryReader.Intent = retry == 0 ? .normal : .refresh
            let destination = try await HikingDiscoveryReader.$intent.withValue(intent) {
                try await runtime.destinationAPI.destination(id, exactBoundary: true, onCache: { _ in })
            }
            guard !Task.isCancelled, available else { return }
            guard destination.id == id, destination.quality == "verified", destination.boundaryRevision == room.boundaryRevision,
                  let shape = destination.geometry, !shape.polygons.isEmpty else { throw ChatMapError.unavailable }
            tiles = ChatBaseMapLoad()
            geometry = shape
            if let point = destination.center ?? shape.polygons.first?.first?.first.flatMap(HikingGeometry.coordinate) {
                center = point
                fit = UUID()
            }
        } catch { if !Task.isCancelled { problem = ChatAttachmentLocation.problem(error) } }
    }

    private func locate() async {
        guard available, let geometry, let revision = room.boundaryRevision else { locating = false; return }
        result = nil; problem = nil
        let epoch = runtime.generation
        defer { if !Task.isCancelled { locating = false } }
        do {
            guard !runtime.transportOffline else { throw URLError(.notConnectedToInternet) }
            let probe = ChatLocationProbe()
            let fix = try await probe.sample()
            try Task.checkCancellation()
            guard epoch == runtime.generation, available, phase == .active else { return }
            let (input, body) = try ChatAttachmentLocation.sample(fix, geometry: geometry, revision: revision)
            let preview: ChatLocPreview = try await runtime.api.post("rooms/\(room.id)/location-preview/", body: body)
            try Task.checkCancellation()
            guard epoch == runtime.generation, available, phase == .active else { return }
            guard let expiry = ChatDate.parse(preview.expiresAt), expiry > Date() else { throw ChatMapError.location }
            result = (input, preview)
        } catch {
            guard !Task.isCancelled else { return }
            updateAuthorization()
            problem = ChatAttachmentLocation.problem(error)
        }
    }
}

/// A map retry never initiates a location request. Late callbacks cannot update a new map.
struct ChatBaseMapLoad {
    let attempt = UUID()
    private var complete = false
    private(set) var retryable = false

    mutating func report(_ ready: Bool, attempt: UUID) {
        guard self.attempt == attempt else { return }
        complete = ready
        retryable = !ready
    }

    mutating func timeout(attempt: UUID) {
        if self.attempt == attempt && !complete { retryable = true }
    }
}
