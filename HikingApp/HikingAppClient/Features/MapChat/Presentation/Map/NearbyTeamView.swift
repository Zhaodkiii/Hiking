import SwiftUI
import CoreLocation

struct NearbyTeamSelection: Identifiable {
    let id = UUID()
    let teams: [NearbyTeam]
}

struct NearbyTeamHost: ViewModifier {
    @Bindable var live: RecordingLiveSession
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        let enabled = live.discoverTeams && recording.phase == .recording && scene == .active &&
            runtime.destinationAPI.accountID != nil
        content
            .task(id: enabled ? runtime.destinationAPI.accountID : nil) {
                guard enabled else { live.team.clearNearby(); return }
                live.team.bind(runtime)
                while !Task.isCancelled {
                    await live.team.updateNearby(recording.location, mapCenter: live.discoveryCenter)
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .sheet(item: $live.nearbySelection) { selection in
                NavigationStack {
                    ScrollView {
                        VStack(spacing: 22) {
                            ForEach(selection.teams) { team in
                                NearbyTeamCard(team: team, live: live)
                            }
                        }.padding()
                    }
                    .navigationTitle("附近队伍")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭", systemImage: "xmark") { live.nearbySelection = nil }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
    }
}

private struct NearbyTeamCard: View {
    let team: NearbyTeam
    @Bindable var live: RecordingLiveSession
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @State private var status: String?
    @State private var busy = false
    @State private var confirmSwitch = false
    @State private var errorText: String?

    private var current: NearbyTeam? { live.team.nearby.first { $0.id == team.id } }
    private var pending: Bool { status == "pending" || (status == nil && team.pending) }

    var body: some View {
        let info = current ?? team
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "person.2.fill").foregroundStyle(.indigo)
                Text(info.title).font(.title3.bold())
                Spacer()
                Text("\(info.count)/\(info.maxPeople) 人").monospacedDigit()
            }
            Text("队长 · \(info.leaderName)")
            if let route = info.routeTitle { Label(route, systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            if let fix = recording.location, (-2...30).contains(-fix.timestamp.timeIntervalSinceNow), fix.horizontalAccuracy <= 100 {
                let meters = fix.distance(from: CLLocation(latitude: info.lat, longitude: info.lon))
                Label("约 \(max(1, Int((meters / 100).rounded())) * 100) 米 · \(info.sourceLabel)", systemImage: "location.circle")
                    .foregroundStyle(.secondary)
            }
            else {
                Label(info.sourceLabel, systemImage: "location.circle").foregroundStyle(.secondary)
            }
            TimelineView(.periodic(from: .now, by: 15)) { context in
                if let age = info.locationAge(at: context.date) {
                    Label(age, systemImage: "clock").foregroundStyle(.secondary)
                }
            }
            Text("入队后可查看队友共享的位置。你的位置默认不共享。")
                .font(.footnote).foregroundStyle(.secondary)
            if let errorText { Text(errorText).foregroundStyle(.red).font(.footnote) }
            if status == "member" {
                Label("已加入队伍", systemImage: "checkmark.circle.fill")
                if live.hasUnsentPhoto {
                    Text("请先处理当前照片，再从队伍列表进入。")
                } else {
                    Button("进入队伍") {
                        if live.joined || live.team.sharing { confirmSwitch = true }
                        else { enter() }
                    }.buttonStyle(.borderedProminent).tint(Color.outingGreen)
                        .confirmationDialog("切换后会退出当前聊天并停止原位置共享，徒步记录继续。",
                                            isPresented: $confirmSwitch, titleVisibility: .visible) {
                            Button("切换到\(team.title)") { enter() }
                        }
                }
            } else if pending {
                Text("已申请，等待队长同意").font(.headline)
                Button("撤回申请") { request("withdraw") }.buttonStyle(.bordered)
            } else if current == nil {
                Text("队伍已移出附近地图").foregroundStyle(.secondary)
            } else {
                let full = info.count >= info.maxPeople
                if status == "rejected" { Text("队长未通过本次申请").foregroundStyle(.secondary) }
                Button { request("apply") } label: {
                    Text(full ? "队伍已满" : "申请加入").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large).tint(Color.outingGreen)
                    .disabled(full).accessibilityIdentifier("team.map.apply")
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .task(id: pending) {
            while pending && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, !busy else { continue }
                do {
                    let value = try await live.team.joinFromMap(planID: team.id, action: "status")
                    guard !Task.isCancelled, !busy else { return }
                    status = value.status
                    errorText = nil
                } catch is CancellationError { return }
                catch {
                    if !Task.isCancelled { errorText = error.localizedDescription }
                    return
                }
            }
        }
    }

    private func enter() {
        guard !busy, !live.hasUnsentPhoto else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await live.enterTeam(team.id, runtime: runtime)
                live.nearbySelection = nil
            } catch is CancellationError {}
            catch { errorText = error.localizedDescription }
        }
    }

    private func request(_ action: String) {
        guard !busy else { return }
        busy = true
        errorText = nil
        Task {
            defer { busy = false }
            do { status = try await live.team.joinFromMap(planID: team.id, action: action).status }
            catch is CancellationError {}
            catch { errorText = error.localizedDescription }
        }
    }
}
