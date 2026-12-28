import SwiftUI
import MapKit

private struct CardList: Decodable { let cards: [ChatTeamCard]; let next: String? }
private struct CardMember: Decodable, Identifiable { let id: String; let name: String; let done: Bool }
private struct MemberList: Decodable { let members: [CardMember]; let next: String? }
private struct MarkItem: Encodable { let expectedVersion: Int; let expectedPersonalRevision: Int; let checked: Bool }
private struct Reminder: Encodable { let expectedVersion: Int; let scope: String; let memberIds: [String]? }

struct ChatCardsView: View {
    let room: ChatRoom
    let tool: ChatTool
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [ChatTeamCard] = []
    @State private var detail: ChatTeamCard?
    @State private var showingCache = false
    @State private var members: [CardMember] = []
    @State private var targets: Set<String> = []
    @State private var outstandingOnly = false
    @State private var writing = false
    @State private var busy = false
    @State private var error: String?
    @State private var closing = false
    @State private var cursor: String?
    private var kind: String { tool.name == "集合点" ? "rally" : tool.name == "装备清单" ? "checklist" : "notice" }
    private var base: String { "teams/\(room.team?.planId ?? "")/" }
    var body: some View {
        List {
            if busy { ProgressView(L10n.ui("正在更新")).frame(maxWidth: .infinity) }
            if let error {
                HStack {
                    Text(error).font(.subheadline)
                    Spacer()
                    Button(L10n.ui("刷新")) {
                        run { if let card = detail ?? tool.card { try await show(card) } else { try await load() } }
                    }.buttonStyle(.borderless)
                }
            }
            if let detail {
                if tool.card == nil {
                    Button(L10n.joining([L10n.ui("全部"), L10n.ui(tool.name)]), systemImage: "chevron.backward") {
                        self.detail = nil; members = []; targets.removeAll(); run { try await load() }
                    }
                }
                if showingCache { Label(L10n.ui("本地快照 · 联网后可操作"), systemImage: "clock") }
                display(detail)
            } else {
                if room.capabilities.contains("team_card_manage") {
                    Button(L10n.joining([L10n.ui("发布"), L10n.ui(tool.name)]), systemImage: "plus.circle.fill") { writing = true }
                }
                ForEach(cards) { card in
                    Button {
                        run { try await show(card) }
                    } label: {
                        Label(card.title, systemImage: card.pinned == true ? "pin.fill" : "doc.text")
                        Spacer()
                        Text(card.state == "active" ? L10n.ui("查看") : L10n.ui("已结束")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if cursor != nil { Button(L10n.ui("加载更多")) { run { try await load(more: true) } } }
                if !busy && error == nil && cards.isEmpty { Text(L10n.joining([L10n.ui("暂无"), L10n.ui(tool.name)])).foregroundStyle(.secondary) }
            }
        }
        .disabled(busy)
        .task {
            if let card = tool.card { run { try await show(card, version: card.version) } }
            else { run { try await load() } }
        }
        .refreshable {
            error = nil
            do { if let detail { try await show(detail) } else { try await load() } }
            catch { self.error = ChatAttachmentError.message(error) }
        }
        .sheet(isPresented: $writing) {
            ChatCardEditor(room: room, kind: kind, name: L10n.ui(tool.name), existing: detail) {
                run { if let detail { try await show(detail) } else { try await load() } }
            }
        }
    }

    @ViewBuilder private func display(_ card: ChatTeamCard) -> some View {
        let path = base + "cards/\(card.id)/"
        let actions = card.allowedActions ?? []
        if card.state == "superseded" {
            Button(L10n.ui("该内容已更新，查看最新版本")) { run { try await show(card) } }
        } else if card.state != "active" {
            ContentUnavailableView(L10n.ui("已结束或不可用"), systemImage: "lock")
        } else {
            Section {
                Text(card.title).font(.title2.bold())
                if let place = card.payload?.pin {
                    let point = place.point.mapCoordinate
                    Map { Marker(place.label, coordinate: point) }.frame(height: 210).clipShape(.rect(cornerRadius: 14))
                    Text(ChatDate.display(card.payload?.meetAt))
                }
                if let body = card.payload?.body ?? card.payload?.note { Text(body) }
                if let counts = card.counts {
                    ProgressView(value: Double(counts.done), total: Double(max(1, counts.total))) {
                        Text(L10n.ui("{1} / {2} 人已完成", "\(counts.done)", "\(counts.total)"))
                    }
                }
                if let stamp = card.myState?.acknowledgedAt { Label(L10n.ui("已确认 ") + ChatDate.display(stamp), systemImage: "checkmark.circle.fill") }
                if actions.contains("ack") {
                    Button(kind == "rally" ? L10n.ui("确认集合点") : L10n.ui("确认收到")) {
                        run {
                            let _: ChatWriteResult = try await runtime.api.put(path + "ack/", body: ["expected_version":card.version])
                            try await show(card)
                        }
                    }
                }
            }
            if let items = card.payload?.items {
                Section(L10n.ui("我的装备")) {
                    ForEach(items) { item in
                        let done = card.myState?.checkedIds?.contains(item.id) == true
                        Button {
                            run {
                                let body = MarkItem(expectedVersion: card.version,
                                    expectedPersonalRevision: card.myState?.personalRevision ?? 0, checked: !done)
                                let _: ChatWriteResult = try await runtime.api.put(base + "checklists/\(card.id)/items/\(item.id)/me/", body: body)
                                try await show(card)
                            }
                        } label: {
                            Label(item.label, systemImage: done ? "checkmark.circle.fill" : "circle")
                        }.disabled(!actions.contains("mark"))
                    }
                }
            }
            if actions.contains("members") {
                Section(L10n.ui("队伍进度")) {
                    Button(L10n.ui("查看队员")) {
                        run {
                            var next: String?
                            var rows: [CardMember] = []
                            repeat {
                                let page: MemberList = try await runtime.api.get(path + "members/",
                                    query: ["version":String(card.version), "status":"all", "cursor":next])
                                rows += page.members
                                next = page.next
                            } while next != nil
                            members = rows
                        }
                    }
                    if !members.isEmpty { Toggle(L10n.ui("只看未完成"), isOn: $outstandingOnly) }
                    ForEach(members.filter { !outstandingOnly || !$0.done }) { member in
                        Button {
                            if !targets.insert(member.id).inserted { targets.remove(member.id) }
                        } label: {
                            Label(member.name, systemImage: member.done ? "checkmark.seal.fill" : targets.contains(member.id) ? "checkmark.circle" : "circle")
                        }.disabled(member.done || (!targets.contains(member.id) && targets.count >= 50))
                    }
                    if actions.contains("remind") {
                        Button(targets.isEmpty ? L10n.ui("提醒未完成队员") : L10n.ui("提醒所选 {1} 人", "\(targets.count)")) {
                            run {
                                let body = Reminder(expectedVersion: card.version, scope: targets.isEmpty ? "pending" : "selected",
                                                    memberIds: targets.isEmpty ? nil : targets.sorted())
                                let result: ChatWriteResult = try await runtime.api.post(path + "reminders/", body: body)
                                error = L10n.ui("已提醒 {1} 人，跳过 {2} 人", "\(result.accepted ?? 0)", "\(result.skipped ?? 0)")
                                targets = []
                            }
                        }
                    }
                }
            }
            if actions.contains("edit") { Button(L10n.ui("修改并发布新版本")) { writing = true } }
            if actions.contains("close") {
                Button(L10n.joining([L10n.ui("结束"), L10n.ui(tool.name)]), role: .destructive) { closing = true }
                    .confirmationDialog(L10n.ui("结束后队员无法继续确认"), isPresented: $closing, titleVisibility: .visible) {
                        Button(L10n.ui("确认结束"), role: .destructive) {
                            run { detail = try await runtime.api.post(path + "close/", body: ["expected_version":card.version]) }
                        }
                    }
            }
        }
    }

    private func show(_ card: ChatTeamCard, version: Int? = nil) async throws {
        if detail == nil, let stored = try? await runtime.store().cachedCard(card, in: room) {
            showingCache = true; detail = stored
        }
        let updated: ChatTeamCard
        do { updated = try await runtime.api.get(base + "cards/\(card.id)/", query: ["version":version.map(String.init)]) }
        catch {
            if case DestinationAPIError.http(let status, _) = error, [401,403,404,410].contains(status) {
                detail = nil; members = []; targets = []; dismiss()
            }
            throw error
        }
        guard updated.id == card.id, room.id == runtime.activeRoom?.id,
              runtime.activeRoom?.team?.membershipEpoch == room.team?.membershipEpoch else { throw ChatFailure.stale }
        try? await runtime.store().rememberCard(updated, in: room)
        members = []; targets = []; detail = updated; showingCache = false
    }
    private func load(more: Bool = false) async throws {
        let page: CardList = try await runtime.api.get(base + "cards/", query: ["kind":kind,"cursor":more ? cursor : nil])
        cards = (more ? cards : []) + page.cards
        cursor = page.next
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = ChatAttachmentError.message(error) }
        }
    }
}

private struct ChatCardEditor: View {
    let room: ChatRoom
    let kind: String
    let name: String
    let existing: ChatTeamCard?
    let completed: () -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var value = ""
    @State private var pin: ChatPin?
    @State private var time = Date().addingTimeInterval(3600)
    @State private var ack = true
    @State private var pinned = false
    @State private var map = false
    @State private var error: String?
    @State private var busy = false
    @State private var key = UUID().uuidString.lowercased()
    @State private var publishedPayload: Data?
    @State private var itemIDs: [String: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.secondary) }
                if kind == "rally" {
                    Button(pin?.label ?? L10n.ui("选择集合点"), systemImage: "mappin.and.ellipse") { map = true }
                        .disabled(room.team?.routeVersionId == nil)
                    DatePicker(L10n.ui("集合时间"), selection: $time, in: Date()...)
                } else {
                    TextField(L10n.ui("标题"), text: $title)
                }
                TextField(kind == "checklist" ? L10n.ui("每行输入一件装备") : kind == "notice" ? L10n.ui("通知内容") : L10n.ui("集合备注"),
                          text: $value, axis: .vertical).lineLimit(4...16)
                if kind != "checklist" { Toggle(L10n.ui("要求队员确认"), isOn: $ack) }
                if kind == "notice" { Toggle(L10n.ui("置顶"), isOn: $pinned) }
                if existing != nil { Text(L10n.ui("修改后队员需要重新确认。")).foregroundStyle(.secondary) }
            }
            .navigationTitle(name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L10n.ui("发布")) { publish() }.disabled(busy) }
            }
            .disabled(busy)
            .sheet(isPresented: $map) {
                if let route = room.team?.routeVersionId {
                    ChatPinPicker(route: route, confirm: L10n.ui("使用此点")) { pin = $0 }
                }
            }
            .onAppear {
                guard let payload = existing?.payload else { return }
                title = payload.title ?? ""
                value = payload.body ?? payload.note ?? payload.items?.map(\.label).joined(separator: "\n") ?? ""
                pin = payload.pin
                time = ChatDate.parse(payload.meetAt) ?? time
                ack = payload.requireAck ?? true
                pinned = existing?.pinned ?? false
            }
        }
    }

    private func publish() {
        guard let team = room.team, runtime.activeRoom?.id == room.id, !busy else { return }
        struct Write: Encodable {
            var expectedVersion: Int?
            var title: String?
            var body: String?
            var requireAck: Bool?
            var pinned: Bool?
            var roomId: String?
            var pin: ChatPin?
            var meetAt: String?
            var note: String?
            var itineraryRevision: Int?
            var items: [ChatTeamCard.Equipment]?
            var memberRevision: Int?
        }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var write = Write(expectedVersion: existing?.version)
        let base = "teams/\(team.planId)/"
        var segment = "notices/"
        if kind == "rally" {
            guard let pin, time > Date(), value.count <= 200 else { error = L10n.ui("请选择集合点和未来时间，备注最多 200 字"); return }
            segment = "rallies/"
            write.pin = pin; write.requireAck = ack; write.note = value; write.meetAt = time.ISO8601Format()
            write.itineraryRevision = team.itineraryRevision
            if existing == nil { write.roomId = room.id }
        } else {
            guard (1...40).contains(clean.count) else { error = L10n.ui("标题需为 1 至 40 字"); return }
            write.title = clean
            if kind == "checklist" {
                segment = "checklists/"
                let lines = value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                guard (1...50).contains(lines.count), Set(lines).count == lines.count, lines.allSatisfy({ (1...40).contains($0.count) })
                else { error = L10n.ui("请填写 1 至 50 件装备，每项最多 40 字且不能重复"); return }
                write.items = lines.map { label in
                    if let item = existing?.payload?.items?.first(where: { $0.label == label }) { return item }
                    let id = itemIDs[label] ?? UUID().uuidString.lowercased()
                    itemIDs[label] = id
                    return .init(itemId: id, label: label)
                }
                if existing == nil { write.memberRevision = team.memberRevision }
            } else {
                guard (1...1000).contains(value.count) else { error = L10n.ui("通知内容需为 1 至 1000 字"); return }
                write.body = value; write.requireAck = ack; write.pinned = pinned
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let payload = try? encoder.encode(write) else { error = L10n.ui("无法生成内容，请检查输入"); return }
        if let publishedPayload, publishedPayload != payload { key = UUID().uuidString.lowercased() }
        publishedPayload = payload
        busy = true
        Task {
            defer { busy = false }
            do {
                if let existing {
                    let _: ChatTeamCard = try await runtime.api.patch(base + segment + existing.id + "/", body: write, key: key)
                } else if kind == "notice" {
                    let _: ChatWriteResult = try await runtime.destinationAPI.send("plans/\(team.planId)/announcements/",
                        method: "POST", body: write, authenticated: true, key: key, noContent: ChatWriteResult())
                } else {
                    let _: ChatTeamCard = try await runtime.api.post(base + segment, body: write, key: key)
                }
                completed(); dismiss()
            } catch { self.error = ChatAttachmentError.message(error) }
        }
    }
}

struct ChatPinnedCardBar: View {
    let room: ChatRoom
    @Environment(ChatRuntime.self) private var runtime
    @State private var opened: ChatTool?

    private var cards: [ChatTeamCard] {
        var byID = [String: ChatTeamCard]()
        for card in room.pinnedCards ?? [] { byID[card.id] = card }
        for card in runtime.messages.compactMap(\.card) {
            if let old = byID[card.id], old.version > card.version { continue }
            byID[card.id] = card
        }
        return byID.values.filter { $0.state == "active" && ($0.pinned == true || $0.kind == "rally") }
            .sorted { $0.kind == $1.kind ? $0.id < $1.id : $0.kind > $1.kind }
    }

    var body: some View {
        if !cards.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(cards) { card in
                        Button {
                            opened = ChatTool(card.name, card: card)
                        } label: {
                            Label(card.title, systemImage: card.kind == "rally" ? "flag.fill" : "pin.fill")
                                .lineLimit(1).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                        }.padding(.horizontal, 14)
                    }
                }
            }.scrollIndicators(.hidden).background(.bar)
            .sheet(item: $opened) { ChatToolView(tool: $0, room: room) }
        }
    }
}
