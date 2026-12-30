import SwiftUI

/// One selected person owns the actions. Membership is never inferred from proximity.
struct PersonActions: View {
    let person: LivePerson
    let live: RecordingLiveSession
    let layer: LiveAvatarLayer
    let onDirect: (ChatRoom, OutingPerson?) -> Void
    var reply: ((LivePerson) -> Void)? = nil
    @Environment(ChatRuntime.self) private var runtime
    @State private var busy = false
    @State private var message: String?
    @State private var result: TrailTeamJoin?
    @State private var expanded = false
    @State private var confirmInvite = false
    @State private var confirmSwitch = false
    @State private var invitationKey = UUID().uuidString
    @State private var operation: Task<Void, Never>?

    private var status: String? { result?.status ?? person.team?.status }
    private var canInvite: Bool {
        guard let outing = person.outing else { return false }
        return outing.visible && outing.invites && !outing.mine && person.team == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let team = person.team {
                teamRow(team)
            } else if let note = person.outing?.note, !note.isEmpty {
                Text(note).font(.subheadline).lineLimit(2)
            }
            if status == "pending" {
                Text(L10n.ui("已申请，等待队长同意")).font(.footnote).foregroundStyle(.secondary)
            } else if status == "rejected" {
                Text(L10n.ui("队长未通过本次申请")).font(.footnote).foregroundStyle(.secondary)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            HStack(spacing: 10) {
                if person.sourceRoomID != nil || person.outing != nil {
                    action(L10n.ui("打招呼"), primary: false) { contact(invite: false) }
                        .accessibilityIdentifier("live.person.greet")
                }
                if let team = person.team {
                    membershipAction(team)
                } else if let reply {
                    action(L10n.ui("群内回复")) { reply(person) }
                } else if canInvite {
                    action(L10n.ui("邀请组队")) { confirmInvite = true }
                        .accessibilityIdentifier("live.person.invite")
                }
            }
        }
        .disabled(busy)
        .overlay { if busy { ProgressView().padding(10).background(.regularMaterial, in: Circle()) } }
        .onDisappear { operation?.cancel() }
        .confirmationDialog(L10n.ui("邀请{1}一起徒步？", person.name), isPresented: $confirmInvite, titleVisibility: .visible) {
            Button(L10n.ui("发送同行邀请")) { contact(invite: true) }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .confirmationDialog(L10n.ui("切换后会退出当前聊天并停止原位置共享，徒步记录继续。"),
                            isPresented: $confirmSwitch, titleVisibility: .visible) {
            if let team = person.team {
                Button(L10n.ui("切换到{1}", team.title)) { enter(team) }
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .onChange(of: person.team?.status) { result = nil }
        .task(id: status) {
            guard let team = person.team, status == "pending" else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                    guard !busy else { continue }
                    let reply = try await live.team.joinFromMap(planID: team.id, action: "status")
                    guard !busy, !Task.isCancelled, status == "pending" else { return }
                    result = reply
                    message = nil
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                    return
                }
            }
        }
    }

    @ViewBuilder private func teamRow(_ team: PersonTeam) -> some View {
        Button {
            withAnimation(.snappy) { expanded.toggle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "person.2.fill").foregroundStyle(Color.outingGreen)
                Text(team.title).lineLimit(1).font(.subheadline.bold())
                Text(team.role == "leader" ? L10n.ui("队长") : L10n.ui("队员"))
                    .font(.caption.bold()).foregroundStyle(Color.outingGreen)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.outingGreen.opacity(0.10), in: Capsule()).fixedSize()
                Spacer(minLength: 0)
                Text(L10n.ui("{1}/{2} 人", "\(result?.count ?? team.count)", "\(team.maxPeople)"))
                    .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: expanded ? "chevron.up" : "chevron.right").font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(Color.outingGreen.opacity(0.075), in: .rect(cornerRadius: 15))
        }.buttonStyle(.plain).accessibilityIdentifier("live.person.team")
        if expanded {
            if !team.leaderName.isEmpty { Text(L10n.ui("队长 · {1}", team.leaderName)).font(.subheadline) }
            if let route = team.routeTitle {
                Label(route, systemImage: "point.bottomleft.forward.to.point.topright.scurvepath").font(.subheadline)
            }
            if status != "member" {
                Text(L10n.ui("入队后可查看队友共享的位置。你的位置默认不共享。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func membershipAction(_ team: PersonTeam) -> some View {
        switch status {
        case "member":
            action(L10n.ui("查看队伍")) {
                guard live.checkTeamSwitch() else { return }
                if live.team.recording && !isCurrent(team) && (live.joined || live.team.sharing) {
                    confirmSwitch = true
                } else { enter(team) }
            }
        case "pending":
            action(L10n.ui("撤回申请")) { request(team, "withdraw") }
        default:
            let full = (result?.count ?? team.count) >= team.maxPeople
            action(full ? L10n.ui("队伍已满") : L10n.ui("申请入队")) { request(team, "apply") }
                .disabled(full).opacity(full ? 0.55 : 1).accessibilityIdentifier("team.map.apply")
        }
    }

    private func action(_ title: String, primary: Bool = true, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 46)
                .foregroundStyle(primary ? Color.white : Color.outingGreen)
                .background(Color.outingGreen.opacity(primary ? 1 : 0.10), in: Capsule())
        }.buttonStyle(.plain)
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        operation = Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch is CancellationError {}
            catch { message = outingError(error) }
        }
    }

    private func request(_ team: PersonTeam, _ action: String) {
        run {
            result = try await live.team.joinFromMap(planID: team.id, action: action)
        }
    }

    private func isCurrent(_ team: PersonTeam) -> Bool {
        live.teamOnMap && live.team.team?.id == team.id
    }

    private func enter(_ team: PersonTeam) {
        run {
            if live.team.recording {
                if !isCurrent(team) { try await live.enterTeam(team.id, runtime: runtime) }
            } else {
                let info = try await live.team.fetch(planID: team.id)
                try Task.checkCancellation()
                live.team.enter(info)
            }
            layer.dismiss()
            live.showingPeople = false
            live.present(.team(.details))
        }
    }

    private func contact(invite: Bool) {
        guard !live.hasUnsentPhoto else { message = L10n.ui("请先处理未发送的图片。"); return }
        run {
            let input: ChatDirectInput
            if let outing = person.outing {
                let target = try await runtime.destinationAPI.outing("contact", .init(id: outing.id))
                guard let token = target.token else { throw ChatFailure.stale }
                input = ChatDirectInput(contactToken: token)
            } else if let room = person.sourceRoomID {
                let target: ChatCard = try await runtime.api.get("rooms/\(room)/authors/\(person.author.id)/card/")
                guard target.actions.contains("direct"), target.author?.id == person.author.id else { throw ChatFailure.stale }
                input = ChatDirectInput(contactId: target.contactId, contactToken: target.contactId == nil ? target.contactToken : nil)
            } else { throw ChatFailure.stale }
            try Task.checkCancellation()
            let direct: ChatRoom = try await runtime.api.post("direct/", body: input)
            try Task.checkCancellation()
            guard direct.type == "direct" else { throw ChatFailure.protocolMismatch }
            if invite, let outing = person.outing, canInvite {
                _ = try await runtime.destinationAPI.outing("invite", .init(id: outing.id, revision: outing.revision,
                    roomId: direct.id), key: invitationKey)
            }
            try Task.checkCancellation()
            onDirect(direct, person.outing)
            layer.dismiss()
        }
    }
}
