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
                Label("登录后进入聊天室", systemImage: "bubble.left.and.bubble.right")
            }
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
    @State private var room: ChatDiscovery?
    @State private var retry = 0
    @State private var failed = false

    var body: some View {
        Group {
            if let room {
                NavigationLink {
                    HikingChatConversation(roomID: room.roomId, startOnMap: true)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.title3).foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("地点聊天室").font(.headline)
                            Text(room.preview?.latestVisibleMessage ?? "查看现场地图，交流沿途见闻")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if let unread = room.preview?.unread, unread > 0 {
                            Text(unread > 99 ? "99+" : String(unread)).font(.caption.bold())
                                .padding(6).foregroundStyle(.white).background(.red, in: Capsule())
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    .padding(14).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain).accessibilityIdentifier("destination.chat")
            } else if failed {
                Button("聊天室加载失败，重试") { retry += 1 }.font(.footnote)
            }
        }
        .task(id: retry) {
            failed = false
            do {
                let page: ChatDiscoveryPage = try await runtime.api.get("rooms/", query: ["destination_id": id])
                room = page.items.first
            } catch { failed = !Task.isCancelled }
        }
    }
}
