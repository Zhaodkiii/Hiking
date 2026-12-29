import SwiftUI

/// Only the card participates in hit testing. The map and its navigation stack stay in place.
struct HikingLivePeoplePanel: View {
    @ObservedObject var layer: LiveAvatarLayer
    let profile: (LivePerson) -> Void
    let onDirect: (ChatRoom, OutingPerson) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var personID: String?
    @State private var busy = false
    @State private var error: String?
    @GestureState private var drag: CGFloat = 0

    private var selected: LivePerson? {
        if layer.selection.count == 1 { return layer.selection.first }
        return layer.selection.first { $0.id == personID }
    }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.24) }

    var body: some View {
        VStack(spacing: 0) {
            if !layer.selection.isEmpty {
                card
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { layer.hike.cardHeight = $0 }
                    .offset(y: drag)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(motion, value: layer.selection.isEmpty)
        .onChange(of: layer.selection.isEmpty) { _, empty in
            if empty { personID = nil }
            else {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
            }
        }
        .onChange(of: selected?.id, initial: true) { _, id in
            error = nil
            layer.hike.selectAvatar(id)
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { layer.dismiss() }
        }
        .task(id: scene == .background ? nil : selected?.id) {
            guard scene != .background, let selected else { layer.hike.clear(); return }
            await layer.hike.watch(selected, api: runtime.destinationAPI)
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            Capsule().fill(.tertiary).frame(width: 38, height: 4)
                .frame(maxWidth: .infinity).frame(height: 20)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3)
                    .updating($drag) { value, offset, _ in offset = max(0, value.translation.height) }
                    .onEnded { value in
                        if value.translation.height > 48 || value.predictedEndTranslation.height > 120 {
                            layer.dismiss()
                        }
                    })
            HStack(spacing: 8) {
                if let person = selected {
                    if layer.selection.count > 1 {
                        Button(L10n.ui("名单"), systemImage: "chevron.left") { personID = nil }
                            .labelStyle(.iconOnly).frame(width: 32, height: 44)
                    }
                    Button {
                        profile(person)
                    } label: {
                        identity(person)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.ui("查看{1}的个人资料", "\(person.name)"))
                    .accessibilityIdentifier("live.person.profile")
                    if let stats = layer.hike.result?.summary {
                        Label(stats.status == "paused" ? L10n.ui("已暂停") : L10n.ui("徒步中"),
                              systemImage: stats.status == "paused" ? "pause.fill" : "figure.hiking")
                            .font(.caption.bold()).foregroundStyle(Color.outingGreen)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                } else {
                    Text(L10n.ui("附近 · {1} 人", "\(layer.selection.count)")).font(.headline)
                    Spacer()
                }
                Button { layer.dismiss() } label: {
                    Image(systemName: "xmark").font(.subheadline.bold())
                        .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.ui("关闭现场信息"))
            }
            if let person = selected {
                ViewThatFits(in: .vertical) {
                    details(person).fixedSize(horizontal: false, vertical: true)
                    ScrollView { details(person) }.scrollBounceBehavior(.basedOnSize)
                }
                .padding(.top, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(layer.selection) { person in
                            Button { personID = person.id } label: {
                                identity(person)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: min(CGFloat(layer.selection.count) * 62, 245))
            }
        }
        .padding(.horizontal, 17).padding(.bottom, 14)
        .frame(maxWidth: 540)
        .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 28))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 4)
        .tint(.outingGreen)
        .padding(.horizontal, 10).padding(.bottom, 6)
        .animation(motion, value: layer.hike.result?.activity)
        .animation(motion, value: layer.hike.selected)
        .accessibilityAction(.escape) { layer.dismiss() }
    }

    private func identity(_ person: LivePerson) -> some View {
        HStack(spacing: 11) {
            ChatPortrait(name: person.name, url: person.author.avatarUrl, size: 46, live: true, look: person.author.avatarLook)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(person.name).font(.headline)
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                }
                Text(person.area).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
    }

    private func details(_ person: LivePerson) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let marker = layer.hike.markers.first(where: { $0.id == layer.hike.selected }) {
                HStack {
                    Label(marker.title, systemImage: "flag.fill").font(.subheadline.bold()).lineLimit(1)
                    Spacer()
                    Button(L10n.ui("返回数据")) { layer.hike.selected = nil }.font(.subheadline)
                }
                if !marker.note.isEmpty { Text(marker.note).font(.subheadline).lineLimit(3) }
                if !marker.photos.isEmpty {
                    TabView {
                        ForEach(marker.photos, id: \.self) { id in
                            LiveMarkerPhoto(session: person.id, file: id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: marker.photos.count > 1 ? .always : .never))
                    .frame(height: 174).background(.black).clipShape(.rect(cornerRadius: 16))
                    .id(marker.id)
                }
            } else if let stats = layer.hike.result?.summary {
                LiveHikeSummary(hike: layer.hike, stats: stats)
            } else {
                HStack {
                    Label(layer.hike.failed ? L10n.ui("暂时无法获取徒步信息") : L10n.ui("仅共享位置"), systemImage: "location.circle")
                    Spacer()
                    Text(person.sampledAt, style: .relative)
                }.font(.footnote).foregroundStyle(.secondary)
            }
            if let outing = person.outing, !person.isMine, layer.hike.selected == nil {
                HStack {
                    if !outing.note.isEmpty { Text(outing.note).lineLimit(2) }
                    if outing.invites && !outing.mine && outing.visible {
                        Spacer()
                        Button(L10n.ui("聊一聊")) { Task { await prepare(outing) } }.disabled(busy)
                    }
                }.font(.subheadline)
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
        }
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

private struct LiveHikeSummary: View {
    let hike: LiveHikeInspector
    let stats: LiveHikeResponse.Stats
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                metric(L10n.ui("距离 km"), String(format: "%.2f", stats.distance / 1000))
                metric(L10n.ui("时长"), String(format: "%02d:%02d:%02d", stats.seconds / 3600,
                                       stats.seconds / 60 % 60, stats.seconds % 60))
                metric(L10n.ui("爬升 m"), String(format: "%.0f", stats.ascent))
                metric(L10n.ui("海拔 m"), stats.altitude.map { String(format: "%.0f", $0) } ?? "—")
            }
            if !stats.route.isEmpty {
                Label(stats.route, systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .font(.subheadline.bold())
            }
            HStack {
                if let stamp = hike.result?.updated {
                    let age = Date().timeIntervalSince1970 - stamp
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.ui("更新于 {1}", Date(timeIntervalSince1970: stamp).formatted(date: .omitted, time: .shortened)))
                        if hike.failed || age > 150 {
                            Text(age > 300 ? L10n.ui("可能离线") : L10n.ui("更新延迟")).foregroundStyle(.orange)
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if hike.result?.track != nil {
                    Button(hike.following ? L10n.ui("停止跟随") : L10n.ui("跟随位置"), systemImage: "location.fill") {
                        hike.toggleFollow()
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LiveMarkerPhoto: View {
    let session: String
    let file: UUID
    @Environment(ChatRuntime.self) private var runtime
    @State private var image: UIImage?
    @State private var failed = false
    private struct Link: Decodable { let url: URL }

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Text(L10n.ui("照片暂不可用")).foregroundStyle(.white) }
            else { ProgressView().tint(.white) }
        }
        .task(id: file) {
            let api = runtime.destinationAPI
            guard let sid = UUID(uuidString: session), let account = api.accountID, api.cloudAllowed() else { return }
            do {
                let backend = HikingOSSBackend(baseURL: api.baseURL, accountID: account, tokens: api.tokens)
                let link: Link = try await backend.liveGet(sid, suffix: "photos/\(file.uuidString.lowercased())/")
                let transfer = HikingOSSFiles.makeTransferSession()
                defer { transfer.finishTasksAndInvalidate() }
                let (data, response) = try await transfer.data(for: HikingOSSFiles.signedRequest(link.url, method: "GET"))
                try HikingOSSFiles.check(response)
                try Task.checkCancellation()
                image = UIImage(data: data)
                failed = image == nil
            } catch { failed = true }
        }
    }
}
