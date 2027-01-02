import SwiftUI

struct HomeLiveReturn {
    let placeID: String
    let focus: (HikingPublishedRoute?) -> Void
}

extension EnvironmentValues {
    @Entry var homeLiveReturn: HomeLiveReturn? = nil
}

struct DestinationMapContext {
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var relation: PlaceRelation = .all
    var previewPage: Int? = nil

    func browseMap(destinationID: String?) -> some View {
        HikingLiveMapPage(destinationID: destinationID, destination: destination, routes: routes, selectRoute: selectRoute)
    }
}

struct HikingChatEntry: View {
    var destinationID: String? = nil
    var planID: String? = nil
    var map: DestinationMapContext?
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.homeLiveReturn) private var home

    var body: some View {
        if let home, home.placeID == destinationID, let map {
            Button { home.focus(map.destination == nil ? map.routes.first : nil) } label: {
                DestinationChatCard(action: L10n.ui("返回现场"), message: L10n.ui("查看线路与现场消息"), map: map)
            }.buttonStyle(.plain)
        } else if let account = planning.api?.accountID {
            if let planID {
                NavigationLink {
                    HikingTeamChatLink(planID: planID)
                } label: {
                    Label(L10n.ui("队伍地图与群聊"), systemImage: "person.3.fill")
                }
            } else if let destinationID {
                DestinationChatLink(id: destinationID, map: map).id("\(account)-\(destinationID)")
            }
        } else if let map {
            NavigationLink {
                map.browseMap(destinationID: destinationID)
            } label: {
                DestinationChatCard(action: L10n.ui("查看地图"), message: L10n.ui("登录后查看现场消息，与徒步者交流"), map: map)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("destination.map")
        } else if planning.api != nil {
            Button(action: planning.signIn) {
                if destinationID != nil {
                    DestinationChatCard(action: L10n.ui("登录进入"), message: L10n.ui("登录后查看现场消息，与徒步者交流"))
                } else {
                    Label(L10n.ui("登录后进入聊天室"), systemImage: "bubble.left.and.bubble.right")
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(destinationID == nil ? "team.chat.signin" : "destination.chat.signin")
        }
    }
}

struct HikingTeamChatLink: View {
    let planID: String
    @Environment(ChatRuntime.self) private var runtime
    @State private var room: ChatRoom?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let room {
                HikingChatConversation(roomID: room.roomId, startOnTeamMap: true)
            } else if let error {
                ContentUnavailableView {
                    Label(L10n.ui("暂时无法进入队伍"), systemImage: "person.2.slash")
                } description: { Text(error) } actions: { Button(L10n.ui("重试")) { attempt += 1 } }
            } else {
                ProgressView(L10n.ui("正在检查队伍成员资格"))
            }
        }
        .task(id: attempt) {
            error = nil
            do { room = try await runtime.api.get("teams/\(planID)/room/") }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct DestinationChatLink: View {
    let id: String
    let map: DestinationMapContext?
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @State private var lifecycle = AppRefreshLifecycle()
    @State private var room: ChatDiscovery?
    @State private var distribution: ChatDistribution?
    @State private var retry = 0
    @State private var failed = false
    @State private var loaded = false
    @State private var serverOffset: TimeInterval = 0

    var body: some View {
        // A persistent container owns the task, including before the first discovery result.
        VStack(spacing: 0) {
            if let map, runtime.disabled || failed || (loaded && room == nil) {
                NavigationLink {
                    map.browseMap(destinationID: id)
                } label: {
                    DestinationChatCard(action: L10n.ui("查看地图"), message: failed ? L10n.ui("现场消息加载失败") : L10n.ui("现场聊天暂未开放"),
                                        map: map)
                }
                .accessibilityIdentifier("destination.map")
                if failed || runtime.disabled {
                    Button(L10n.ui("重新连接现场")) {
                        if runtime.disabled { Task { await runtime.retryService() } } else { retry += 1 }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
                }
            } else if runtime.disabled {
                Button { Task { await runtime.retryService() } } label: {
                    DestinationChatCard(action: L10n.ui("重试"), message: L10n.ui("现场群聊暂未开放"))
                }
            } else if let room {
                NavigationLink {
                    HikingLiveMapPage(destinationID: id, destination: map?.destination, routes: map?.routes ?? [],
                                      selectRoute: map?.selectRoute)
                } label: {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        let now = context.date.addingTimeInterval(serverOffset)
                        DestinationChatCard(
                            action: L10n.ui("进入现场"),
                            message: room.preview?.latestVisibleMessage ?? (room.state == "read_only"
                                ? L10n.ui("当前仅可查看历史消息") : L10n.ui("还没有消息，聊聊沿途见闻吧")),
                            unread: room.preview?.unread ?? 0,
                            metadata: presence(for: room, now: now),
                            messageTime: messageTime(for: room, now: now), map: map
                        )
                    }
                }
                .accessibilityIdentifier("destination.chat")
            } else if failed {
                Button { retry += 1 } label: {
                    DestinationChatCard(action: L10n.ui("重试"), message: L10n.ui("暂时无法获取现场消息"))
                }
            } else if !loaded {
                DestinationChatCard(action: L10n.ui("进入现场"), message: L10n.ui("正在获取现场消息"), map: map)
                    .redacted(reason: .placeholder)
                    .accessibilityLabel(L10n.ui("正在获取现场消息"))
            }
        }
        .buttonStyle(.plain)
        .onChange(of: runtime.threads.first { $0.roomId == room?.roomId }) { previous, current in
            guard previous != current else { return }
            retry += 1
        }
        .onChange(of: phase, initial: true) { _, phase in lifecycle.update(phase) }
        .task(id: "\(retry)-\(lifecycle.active)-\(runtime.disabled)") {
            guard lifecycle.active, !runtime.disabled else { return }
            await refresh()
        }
    }

    private func refresh() async {
        failed = false
        loaded = false
        do {
            let page = try await runtime.destinationAPI.discoverRooms(["destination_id": id])
            try Task.checkCancellation()
            if let server = try? ChatWire.date(page.serverTime) {
                serverOffset = server.timeIntervalSinceNow
            }
            distribution = nil
            room = page.items.first { $0.destinationId.caseInsensitiveCompare(id) == .orderedSame }
            loaded = true
            guard let room, room.state == "open", map == nil || map?.destination != nil else { return }
            let preview = room.preview
            if let range = preview?.presenceRange, !range.isEmpty,
               let stamp = preview?.validUntil, let expiry = try? ChatWire.date(stamp),
               expiry > Date().addingTimeInterval(serverOffset) {
                try await waitForBatch(expiry)
            }
            // Only anonymous aggregate data. Never fetch the public avatar layer here.
            while !Task.isCancelled {
                let live: ChatDistribution
                do { live = try await runtime.api.get("rooms/\(room.roomId)/presence/") }
                catch { return }
                try Task.checkCancellation()
                distribution = live
                guard ["available", "insufficient"].contains(live.status),
                      let expiry = try? ChatWire.date(live.validUntil) else { return }
                try await waitForBatch(expiry)
            }
        } catch {
            guard !Task.isCancelled else { return }
            room = nil
            failed = true
        }
    }

    private func waitForBatch(_ expiry: Date) async throws {
        let delay = expiry.timeIntervalSinceNow - serverOffset + 0.5
        try await Task.sleep(for: .seconds(max(5, min(delay, 120))))
    }

    private func messageTime(for room: ChatDiscovery, now: Date) -> String? {
        guard let stamp = room.preview?.publishedAt, let sent = try? ChatWire.date(stamp) else { return nil }
        let seconds = max(0, Int(now.timeIntervalSince(sent)))
        switch seconds {
        case ..<60: return L10n.ui("刚刚")
        case ..<3600: return L10n.ui("{1} 分钟前", "\(seconds / 60)")
        case ..<86400: return L10n.ui("{1} 小时前", "\(seconds / 3600)")
        default: return sent.formatted(.dateTime.month().day())
        }
    }

    private func presence(for room: ChatDiscovery, now: Date) -> String? {
        let expiry = distribution?.validUntil ?? room.preview?.validUntil
        let range = distribution == nil ? room.preview?.presenceRange : distribution?.range
        guard let range, !range.isEmpty, let expiry, let date = try? ChatWire.date(expiry), date > now else { return nil }
        return L10n.ui("近 2 分钟有 {1} 人共享", "\(range)")
    }
}

private struct DestinationChatCard: View {
    @Environment(ChatRuntime.self) private var runtime
    let action: String
    let message: String
    var unread = 0
    var metadata: String?
    var messageTime: String?
    var map: DestinationMapContext?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if let map, let destination = map.destination, let page = map.previewPage {
            let height: CGFloat = map.routes.isEmpty ? 180 : 208
            let group = Array(map.routes.dropFirst(page * 3).prefix(3))
            DestinationTrailPreview(destination:destination,routes:group,previewHeight:height,
                                    showAll:true,paletteOffset:page * 3,boundaryAPI:runtime.destinationAPI)
                .frame(maxWidth:.infinity,minHeight:height)
                .background(Color(uiColor:.secondarySystemBackground))
                .clipShape(.rect(cornerRadius: 13))
                .contentShape(Rectangle())
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(L10n.ui("查看{1}现场地图", "\(destination.name)"))
                .accessibilityValue(group.map(\.title).joined(separator: "、"))
        } else if let map, map.destination == nil {
            Label(L10n.ui("在现场地图中查看"), systemImage: "map")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(.white)
                .background(HikingDiscoveryStyle.action, in: .capsule)
        } else {
            overview
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L10n.ui("现场地图")).font(.headline)
                if unread > 0 {
                    Text(unread > 99 ? "99+" : String(unread))
                        .font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(minHeight: 19)
                        .background(.red, in: Capsule())
                        .accessibilityLabel(L10n.ui("{1} 条未读", "\(unread)"))
                }
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Text(action).font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.foregroundStyle(HikingDiscoveryStyle.forest)
            }
            if let map, let destination = map.destination {
                DestinationTrailPreview(destination: destination, routes: map.routes, boundaryAPI: runtime.destinationAPI)
                let count = map.relation == .all ? max(map.routes.count, destination.publishedRouteCount) : map.routes.count
                Text([L10n.ui("{1} 条线路", String(count)), metadata].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let metadata {
                Text(metadata).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .foregroundStyle(HikingDiscoveryStyle.forest)
                Text(message)
                    .lineLimit(size.isAccessibilitySize ? nil : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let messageTime, !size.isAccessibilitySize {
                    Text(messageTime).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
            }
            .font(.subheadline)
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(.quaternary.opacity(0.46), in: .rect(cornerRadius: 10))
        }
        .padding(13)
        .background(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : Color(uiColor: .systemBackground),
                    in: .rect(cornerRadius: 21))
        .overlay { RoundedRectangle(cornerRadius: 21).strokeBorder(.quaternary) }
        .shadow(color: .black.opacity(0.055), radius: 8, y: 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
