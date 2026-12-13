import SwiftUI

struct HikingChatEntry: View {
    var destinationID: String? = nil
    var planID: String? = nil
    @Environment(\.hikingPlanningActions) private var planning

    var body: some View {
        if let account = planning.api?.accountID {
            if let planID {
                NavigationLink {
                    HikingTeamChatLink(planID: planID)
                } label: {
                    Label("队伍地图与群聊", systemImage: "person.3.fill")
                }
            } else if let destinationID {
                DestinationChatLink(id: destinationID).id("\(account)-\(destinationID)")
            }
        } else if planning.api != nil {
            Button(action: planning.signIn) {
                if destinationID != nil {
                    DestinationChatCard(action: "登录进入", message: "登录后查看现场消息，与徒步者交流")
                } else {
                    Label("登录后进入聊天室", systemImage: "bubble.left.and.bubble.right")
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
                HikingChatConversation(roomID: room.roomId, startOnMap: true)
            } else if let error {
                ContentUnavailableView {
                    Label("暂时无法进入队伍", systemImage: "person.2.slash")
                } description: { Text(error) } actions: { Button("重试") { attempt += 1 } }
            } else {
                ProgressView("正在检查队伍成员资格")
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
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var phase
    @State private var room: ChatDiscovery?
    @State private var distribution: ChatDistribution?
    @State private var retry = 0
    @State private var failed = false
    @State private var loaded = false
    @State private var serverOffset: TimeInterval = 0

    var body: some View {
        // A persistent container owns the task, including before the first discovery result.
        VStack(spacing: 0) {
            if runtime.disabled {
                Button { Task { await runtime.retryService() } } label: {
                    DestinationChatCard(action: "重试", message: "现场群聊暂未开放")
                }
            } else if let room {
                NavigationLink {
                    HikingChatConversation(roomID: room.roomId, startOnMap: true)
                } label: {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        let now = context.date.addingTimeInterval(serverOffset)
                        DestinationChatCard(
                            action: "进入现场",
                            message: room.preview?.latestVisibleMessage ?? (room.state == "read_only"
                                ? "当前仅可查看历史消息" : "还没有消息，聊聊沿途见闻吧"),
                            unread: room.preview?.unread ?? 0,
                            metadata: metadata(for: room, now: now)
                        )
                    }
                }
                .accessibilityIdentifier("destination.chat")
            } else if failed {
                Button { retry += 1 } label: {
                    DestinationChatCard(action: "重试", message: "暂时无法获取现场消息")
                }
            } else if !loaded {
                DestinationChatCard(action: "进入现场", message: "正在获取现场消息")
                    .redacted(reason: .placeholder)
                    .accessibilityLabel("正在获取现场消息")
            }
        }
        .buttonStyle(.plain)
        .onChange(of: runtime.threads.first { $0.roomId == room?.roomId }) { previous, current in
            guard previous != current else { return }
            retry += 1
        }
        .task(id: "\(retry)-\(phase == .active)-\(runtime.disabled)") {
            guard phase == .active, !runtime.disabled else { return }
            await refresh()
        }
    }

    private func refresh() async {
        failed = false
        loaded = false
        do {
            let page: ChatDiscoveryPage = try await runtime.api.get("rooms/", query: ["destination_id": id])
            try Task.checkCancellation()
            if let server = try? ChatWire.date(page.serverTime) {
                serverOffset = server.timeIntervalSinceNow
            }
            distribution = nil
            room = page.items.first { $0.destinationId.caseInsensitiveCompare(id) == .orderedSame }
            loaded = true
            guard let room, room.state == "open" else { return }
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

    private func metadata(for room: ChatDiscovery, now: Date) -> String? {
        var parts: [String] = []
        if let stamp = room.preview?.publishedAt, let sent = try? ChatWire.date(stamp) {
            let seconds = max(0, Int(now.timeIntervalSince(sent)))
            switch seconds {
            case ..<60: parts.append("刚刚")
            case ..<3600: parts.append("\(seconds / 60) 分钟前")
            case ..<86400: parts.append("\(seconds / 3600) 小时前")
            default: parts.append(sent.formatted(.dateTime.month().day()))
            }
        }
        let expiry = distribution?.validUntil ?? room.preview?.validUntil
        let range = distribution == nil ? room.preview?.presenceRange : distribution?.range
        if let range, !range.isEmpty, let expiry, let date = try? ChatWire.date(expiry), date > now {
            parts.append("近 2 分钟有 \(range) 人共享")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "　·　")
    }
}

private struct DestinationChatCard: View {
    let action: String
    let message: String
    var unread = 0
    var metadata: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(red: 0.082, green: 0.60, blue: 0.38))
                    .frame(width: 8, height: 8)
                    .background(Circle().fill(.green.opacity(0.12)).padding(-4))
                    .padding(.leading, 3)
                    .accessibilityHidden(true)
                Text("现场群聊")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(scheme == .dark ? .mint : Color(red: 0.06, green: 0.45, blue: 0.32))
                if unread > 0 {
                    Text(unread > 99 ? "99+" : String(unread))
                        .font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(minHeight: 19)
                        .background(Color(red: 0.89, green: 0.36, blue: 0.27), in: Capsule())
                        .accessibilityLabel("\(unread) 条未读")
                }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Text(action).font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right").font(.caption2.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(Color(red: 0.071, green: 0.388, blue: 0.267), in: Capsule())
            }
            Text(message)
                .font(.callout.weight(.semibold))
                .lineLimit(size.isAccessibilitySize ? nil : 1)
                .foregroundStyle(HikingDiscoveryStyle.forest)
                .padding(.top, 14)
            if let metadata {
                Text(metadata)
                    .font(.footnote)
                    .foregroundStyle(scheme == .dark ? .secondary : Color(red: 0.36, green: 0.45, blue: 0.40))
                    .padding(.top, 10)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(scheme == .dark ? HikingDiscoveryStyle.card : Color(red: 0.929, green: 0.965, blue: 0.925),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
