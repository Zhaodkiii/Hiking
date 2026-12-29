import SwiftUI

struct HikingPublisherRow: View {
    let api: DestinationAPI
    let versionID: String
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    @State private var publisher: HikingPublisher?
    @State private var failed = false

    var body: some View {
        HStack {
            if let author = publisher?.profile {
                NavigationLink {
                    HikingUserPage(api: api, id: author.publicId, selectRoute: selectRoute)
                } label: {
                    HStack {
                        HikerAvatar(url: author.avatarUrl, size: 46, look: author.avatarLook)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if author.verified == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue) }
                                Text(author.nickname).font(.headline).lineLimit(1)
                                Text(L10n.ui("发布者")).font(.caption).foregroundStyle(.teal)
                            }
                            Text(L10n.ui("{1} 更新 · {2} 条公开线路", "\(publisher?.updated ?? "")", "\(author.routeCount)"))
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                FollowButton(api: api, author: author) { publisher?.profile = $0 }
            } else if failed {
                Button(L10n.ui("重新加载发布者")) { Task { await load() } }.font(.footnote)
            } else if let publisher {
                Label(L10n.ui("发布者未公开 · {1} 更新", "\(publisher.updated)"), systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary).font(.footnote)
            } else { ProgressView() }
        }.frame(minHeight: 46).task(id: versionID) { await load() }
    }
    private func load() async {
        do {
            let value: HikingPublisher = try await api.profileData("route-versions/\(versionID)/publisher/")
            try Task.checkCancellation()
            publisher = value
            failed = false
        } catch { if !Task.isCancelled { publisher = nil; failed = true } }
    }
}

private struct FollowButton: View {
    let api: DestinationAPI
    let author: Hiker
    let changed: (Hiker) -> Void
    @Environment(\.hikingPlanningActions) private var planning
    @State private var busy = false
    @Environment(\.appFeedback) private var feedback
    private struct Result: Decodable {
        let following: Bool
        let followsMe: Bool
        let isMutual: Bool
        let relationRevision: Int
        let contactId: String?
    }

    var body: some View {
        if !author.isSelf && author.publicId != "demo" {
            Button(author.isMutual == true ? L10n.ui("互相关注") : author.following ? L10n.ui("已关注") : author.followsMe == true ? L10n.ui("回关") : L10n.ui("＋ 关注")) {
                guard planning.api?.accountID != nil, api.accountID != nil else { planning.signIn(); return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        let result: Result = try await api.send("profiles/\(author.publicId)/follow/",
                            method: author.following ? "DELETE" : "PUT", body: nil as String?, authenticated: true)
                        var value = author
                        value.following = result.following
                        value.isMutual = result.isMutual
                        value.followsMe = result.followsMe
                        value.relationRevision = result.relationRevision
                        value.contactId = result.contactId
                        changed(value)
                    } catch { if !Task.isCancelled { feedback.error(L10n.ui("关注状态更新失败，请稍后重试"), source: "profile.follow") } }
                }
            }
            .fixedSize().buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline.bold())
            .disabled(busy)
        }
    }
}

struct HikingUserPage: View {
    let api: DestinationAPI
    let id: String
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var preview: Hiker?
    var startChat: (() -> Void)?
    var relationChanged: (() -> Void)?
    @Environment(ChatRuntime.self) private var runtime: ChatRuntime?
    @State private var direct: ChatRoom?
    @State private var opening = false
    @State private var photos = false
    @Environment(\.appFeedback) private var feedback
    @State private var page: HikingAuthorPage?
    @State private var failed = false
    @State private var busy = false
    @State private var selected: HikingHomeDestination?
    @Namespace private var transition

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if let author = page?.profile {
                    HikerHeader(profile: author) {
                        FollowButton(api: api, author: author) {
                            page?.profile = $0
                            relationChanged?()
                        }
                        if let startChat, !author.isSelf {
                            Button(L10n.ui("私聊"), systemImage: "message.fill", action: startChat)
                                .buttonStyle(.borderedProminent).tint(.blue)
                        } else if let runtime, author.isMutual == true, let contact = author.contactId {
                            Button(L10n.ui("私聊"), systemImage: "message.fill") {
                                opening = true
                                Task {
                                    defer { opening = false }
                                    do {
                                        direct = try await runtime.api.post("direct/", body: ChatDirectInput(contactId: contact))
                                    } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "profile.chat") } }
                                }
                            }.buttonStyle(.borderedProminent).tint(.blue).disabled(opening)
                        }
                    }
                    Picker(L10n.ui("公开内容"), selection: $photos) {
                        Text(L10n.ui("线路 {1}", "\(author.routeCount)")).tag(false)
                        Text(L10n.ui("照片 {1}", "\(page?.photoCount ?? 0)")).tag(true)
                    }.pickerStyle(.segmented).padding(.horizontal, 18)
                    if photos {
                        PublicPhotoGrid(api: api, routes: page?.items ?? []) { selected = .route($0) }
                    } else {
                        if author.routeCount == 0 {
                            ContentUnavailableView(L10n.ui("暂无公开线路"), systemImage: "map")
                        }
                        ForEach(page?.items ?? []) { route in
                            HikingHomeRouteCard(api: api, detailTransition: transition, navigate: { selected = $0 },
                                showMap: { selected = .route(route) }, route: route).profileCard()
                        }
                    }
                } else if preview?.isPublic == false {
                    ContentUnavailableView(L10n.ui("主页未公开"), systemImage: "lock",
                        description: Text(L10n.ui("访客无法查看你的资料。可在编辑资料中开启公开主页。"))).padding(.top, 160)
                }
                if failed || page?.nextCursor != nil {
                    Button(failed ? L10n.ui("暂时无法查看，轻点重试") : L10n.ui("加载更多")) {
                        Task { await load(cursor: page?.nextCursor) }
                    }.disabled(busy).padding(.top, page == nil ? 170 : 0)
                }
                if busy { ProgressView().padding(.top, page == nil ? 180 : 0) }
            }.padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top).background(Color(uiColor: .systemGroupedBackground))
        .scrollEdgeEffectHidden(true, for: .top)
        .navigationTitle(preview == nil ? L10n.ui("个人主页") : L10n.ui("主页预览"))
        .navigationBarTitleDisplayMode(.inline).toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
            if let author = page?.profile, !author.isSelf, id != "demo" {
                ToolbarItem(placement: .topBarTrailing) {
                    CommunityReportButton(api: api, target: id).labelStyle(.iconOnly)
                }
            }
        }
        .navigationDestination(item: $direct) { HikingChatConversation(roomID: $0.id) }
        .navigationDestination(item: $selected) { destination in
            if case let .route(route) = destination {
                HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
            }
        }
        .task {
            if page == nil {
                await load()
            } else {
                do {
                    let fresh: HikingAuthorPage = try await api.profileData("profiles/\(id)/")
                    try Task.checkCancellation()
                    if fresh.profile.routeCount != page?.profile.routeCount { page = fresh }
                    else { page?.profile = fresh.profile }
                } catch { if !Task.isCancelled { page = nil; failed = true } }
            }
        }
        .refreshable { await load() }
    }

    private func load(cursor: String? = nil) async {
        guard !busy, preview?.isPublic != false else { return }
        busy = true
        defer { busy = false }
        do {
            var value: HikingAuthorPage = try await api.profileData("profiles/\(id)/", cursor: cursor)
            try Task.checkCancellation()
            if let previous = page?.items, cursor != nil {
                value.photoCount = page?.photoCount
                let ids = Set(previous.map(\.id))
                value.items = previous + value.items.filter { !ids.contains($0.id) }
            }
            page = value
            failed = false
        } catch {
            if !Task.isCancelled { failed = true; if cursor == nil { page = nil } }
        }
    }
}

private struct PublicPhotoGrid: View {
    let api: DestinationAPI
    let routes: [HikingPublishedRoute]
    let open: (HikingPublishedRoute) -> Void

    private struct Photo: Identifiable {
        let id: UUID
        let thumbnail: UUID
        let route: HikingPublishedRoute
    }
    private var album: [Photo] {
        var seen = Set<UUID>()
        var result = [Photo]()
        for route in routes {
            for photo in route.publicAlbum where seen.insert(photo.fileId).inserted {
                result.append(Photo(id: photo.fileId, thumbnail: photo.thumbnailFileId, route: route))
            }
        }
        return result
    }
    var body: some View {
        let photos = album
        if photos.isEmpty {
            ContentUnavailableView(L10n.ui("当前线路暂无公开照片"), systemImage: "photo")
        } else {
            LazyVGrid(columns: [.init(.adaptive(minimum: 104, maximum: 174), spacing: 4)], spacing: 4) {
                ForEach(photos) { photo in
                    Button { open(photo.route) } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                            GeometryReader { proxy in
                                HikingRoutePublicThumbnail(api: api, route: photo.route, fileID: photo.thumbnail,
                                    width: proxy.size.width, height: proxy.size.height)
                            }
                        }.clipShape(.rect(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityLabel(L10n.ui("查看「{1}」线路照片", "\(photo.route.title)"))
                }
            }.padding(.horizontal, 12)
        }
    }
}
