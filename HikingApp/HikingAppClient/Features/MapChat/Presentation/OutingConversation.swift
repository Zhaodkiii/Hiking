import SwiftUI

@MainActor @Observable
final class OutingConversation {
    var data: OutingChatContext?
    var busy = false
    var error: String?
    var sentID: String?
    private var roomID = ""
    private var targetID: String?
    private var request = UUID()
    private var keys: [String: String] = [:]

    var invitable: OutingPerson? {
        guard let data, let target = data.target, target.invites,
              !data.cards.contains(where: { $0.day == target.day && $0.destinationId == target.destinationId &&
                  ($0.state == "pending" || $0.state == "accepted") }) else { return nil }
        return target
    }

    func refresh(room: String, target: String?, runtime: ChatRuntime) async {
        guard runtime.activeRoom?.id == room else { return }
        roomID = room
        targetID = target
        let ticket = UUID()
        request = ticket
        do {
            let result = try await runtime.destinationAPI.outingContext(room, target: target)
            guard request == ticket, runtime.activeRoom?.id == room else { return }
            data = result
        } catch {
            if !Task.isCancelled && request == ticket {
                data = nil
                if target != nil || runtime.messages.contains(where: { $0.outing == true }) {
                    self.error = outingError(error)
                }
            }
        }
    }

    func retry(_ runtime: ChatRuntime) async {
        error = nil
        await refresh(room: roomID, target: targetID, runtime: runtime)
    }

    func act(_ action: String, id: String, revision: Int? = nil, runtime: ChatRuntime) {
        guard !busy, runtime.activeRoom?.id == roomID else { return }
        busy = true
        error = nil
        let signature = action + id + String(revision ?? 0)
        let key = keys[signature] ?? UUID().uuidString
        keys[signature] = key
        Task {
            defer { busy = false }
            do {
                let result = try await runtime.destinationAPI.outing(action,
                    .init(id: id, revision: revision, roomId: action == "invite" ? roomID : nil), key: key)
                keys[signature] = nil
                await runtime.refreshOutingMessages(in: roomID)
                if action == "invite" { sentID = result.id }
            } catch { self.error = outingError(error) }
            await refresh(room: roomID, target: targetID, runtime: runtime)
        }
    }
}

struct OutingChatHeader: View {
    let model: OutingConversation
    let focus: String?
    @Environment(ChatRuntime.self) private var runtime
    @State private var leaving: OutingCard?
    @State private var selected: OutingCard?
    private var active: [OutingCard] {
        guard let data = model.data else { return [] }
        let current = data.cards.filter { $0.day >= data.today && ($0.state == "accepted" || $0.state == "pending") }
        guard let first = current.first(where: { $0.id == focus }) else { return current }
        return [first] + current.filter { $0.id != first.id }
    }
    var body: some View {
        VStack(spacing: 4) {
            if let error = model.error {
                Button(error + L10n.ui(" · 刷新")) { Task { await model.retry(runtime) } }.font(.footnote)
            }
            if let target = model.data?.target, !active.contains(where: { $0.destinationId == target.destinationId && $0.day == target.day }) {
                Label(target.destination + " · " + target.day, systemImage: "mountain.2")
                    .font(.subheadline).padding(8)
            }
            if !active.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(active) { card in
                            Button {
                                if card.state == "accepted" { leaving = card } else { selected = card }
                            } label: {
                                Label(card.summary + (card.state == "accepted" ? L10n.ui(" · 两人同行 ›") : L10n.ui(" · 同行邀请 ›")),
                                      systemImage: "person.2.fill")
                                    .font(.subheadline.bold()).padding(10)
                                    .background(Color.outingGreen.opacity(0.1), in: Capsule())
                            }.tint(Color.outingGreen)
                        }
                    }.padding(.horizontal)
                }
            }
        }
        .confirmationDialog(L10n.ui("取消同行后，恢复原来的出行登记。"), isPresented: .init(
            get: { leaving != nil }, set: { if !$0 { leaving = nil } }), titleVisibility: .visible, presenting: leaving) { card in
            Button(L10n.ui("取消同行"), role: .destructive) { model.act("leave", id: card.id, runtime: runtime) }
        }
        .sheet(item: $selected) { card in
            if let current = model.data?.cards.first(where: { $0.id == card.id }) {
                OutingMessageCard(model: model, card: current).padding()
                    .presentationDetents([.medium]).presentationDragIndicator(.visible)
                    .onChange(of: current.state) { selected = nil }
            }
        }
    }
}

struct OutingMessageCard: View {
    let model: OutingConversation
    let card: OutingCard
    @Environment(ChatRuntime.self) private var runtime
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(L10n.ui("同行邀请"), systemImage: "person.2").font(.headline)
            Text(card.summary)
            Text(card.departure.map { String($0.prefix(5)) + L10n.ui(" 出发") } ?? L10n.ui("出发时间待定"))
                .font(.subheadline).foregroundStyle(.secondary)
            Divider()
            switch card.state {
            case "pending":
                if card.incoming {
                    HStack {
                        Button(L10n.ui("婉拒")) { model.act("decline", id: card.id, runtime: runtime) }.buttonStyle(.bordered)
                        Button(L10n.ui("同意同行")) { model.act("accept", id: card.id, runtime: runtime) }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Text(L10n.ui("等待对方同意"))
                    Button(L10n.ui("撤回邀请")) { model.act("revoke", id: card.id, runtime: runtime) }.buttonStyle(.bordered)
                }
            case "accepted":
                Label(L10n.ui("已同意同行"), systemImage: "checkmark.circle.fill").foregroundStyle(Color.outingGreen)
                Text(L10n.ui("你和{1}已确认同行", "\(card.name)")).font(.footnote)
            case "declined": Text(L10n.ui("已婉拒"))
            case "revoked": Text(L10n.ui("已撤回"))
            case "left": Text(L10n.ui("已取消同行"))
            default: Text(L10n.ui("已失效"))
            }
        }.frame(maxWidth: 265, alignment: .leading).tint(Color.outingGreen).disabled(model.busy)
    }
}
