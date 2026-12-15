import SwiftUI

struct HikingLivePeoplePanel: View {
    @ObservedObject var layer: LiveAvatarLayer
    let profile: (LivePerson) -> Void
    let mention: (LivePerson) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @State private var personID: String?
    let onDirect: (ChatRoom, OutingPerson) -> Void
    @State private var busy = false
    @State private var error: String?

    private var selected: LivePerson? {
        if layer.selection.count == 1 { return layer.selection.first }
        return layer.selection.first { $0.id == personID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let person = selected {
                    ScrollView { details(person) }
                } else {
                    List(layer.selection) { person in
                        Button {
                            personID = person.id
                        } label: {
                            HStack(spacing: 12) {
                                ChatPortrait(name: person.name, url: person.author.avatarUrl, size: 46, live: true)
                                name(person)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(selected == nil ? "附近 · \(layer.selection.count) 人" : "现场信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selected != nil, layer.selection.count > 1 {
                    ToolbarItem(placement: .navigation) {
                        Button("名单", systemImage: "chevron.left") { personID = nil }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭", systemImage: "xmark", role: .close) { layer.dismiss() }
                }
            }
        }
        .tint(Color.outingGreen)
        .presentationBackground(Color(uiColor: .systemBackground))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: selected?.id) { error = nil }
    }

    private func name(_ person: LivePerson) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(person.name).font(.headline)
            Text(person.area).font(.subheadline)
            Text(person.sampledAt, style: .relative).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func details(_ person: LivePerson) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                ChatPortrait(name: person.name, url: person.author.avatarUrl, size: 76, live: true)
                name(person)
                Spacer()
            }
            Label("仅显示大致位置", systemImage: "location.circle")
                .font(.footnote).foregroundStyle(.secondary)
            if let note = person.outing?.note, !note.isEmpty { Text(note).font(.body) }
            if !person.isMine {
                Divider()
                Button { profile(person) } label: {
                    HStack {
                        Text("查看个人资料")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                HStack {
                    Button { mention(person) } label: {
                        Label("群内回复", systemImage: "bubble.left")
                    }.buttonStyle(OutingButton(secondary: person.outing?.invites == true))
                    if let outing = person.outing, outing.invites, !outing.mine, outing.visible {
                        Button {
                            Task { await prepare(outing) }
                        } label: {
                            Label("聊一聊", systemImage: "bubble.left.and.bubble.right")
                        }
                        .buttonStyle(OutingButton())
                        .disabled(busy)
                    }
                }
            }
        }.padding(20)
    }

    private func prepare(_ outing: OutingPerson) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let response = try await runtime.destinationAPI.outing("contact", .init(id: outing.id))
            guard let token = response.token, selected?.outing?.id == outing.id else { return }
            let direct: ChatRoom = try await runtime.api.post("direct/", body: ChatDirectInput(contactToken: token))
            guard selected?.outing?.id == outing.id else { return }
            onDirect(direct, outing)
            layer.dismiss()
        } catch { self.error = outingError(error) }
    }
}
