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
                        HikerAvatar(url: author.avatarUrl, size: 46)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if author.verified == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue) }
                                Text(author.nickname).font(.headline).lineLimit(1)
                                Text("发布者").font(.caption).foregroundStyle(.teal)
                            }
                            Text("\(publisher?.updated ?? "") 更新 · \(author.routeCount) 条公开线路")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                FollowButton(api: api, author: author) { publisher?.profile?.following = $0 }
            } else if failed {
                Button("重新加载发布者") { Task { await load() } }.font(.footnote)
            } else if let publisher {
                Label("发布者未公开 · \(publisher.updated) 更新", systemImage: "person.crop.circle")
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
    let changed: (Bool) -> Void
    @Environment(\.hikingPlanningActions) private var planning
    @State private var busy = false
    @State private var failed = false
    private struct Result: Decodable { let following: Bool }

    var body: some View {
        if !author.isSelf && author.publicId != "demo" {
            Button(author.following ? "已关注" : "＋ 关注") {
                guard planning.api?.accountID != nil, api.accountID != nil else { planning.signIn(); return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        let result: Result = try await api.send("profiles/\(author.publicId)/follow/",
                            method: author.following ? "DELETE" : "PUT", body: nil as String?, authenticated: true)
                        changed(result.following)
                    } catch { failed = true }
                }
            }
            .fixedSize().buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline.bold())
            .disabled(busy).alert("关注状态更新失败，请稍后重试", isPresented: $failed) { Button("好") {} }
        }
    }
}

struct HikingUserPage: View {
    let api: DestinationAPI
    let id: String
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var preview: Hiker?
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
                        FollowButton(api: api, author: author) { page?.profile.following = $0 }
                    }
                    HStack {
                        Text("公开线路").font(.headline)
                        Spacer()
                        Group {
                            if let photos = page?.photoCount, photos > 0 {
                                Text("\(author.routeCount) 条线路 · \(photos) 张照片")
                            } else { Text("\(author.routeCount) 条线路") }
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.horizontal, 24)
                    if author.routeCount == 0 {
                        ContentUnavailableView("暂无公开线路", systemImage: "map")
                    }
                    ForEach(page?.items ?? []) { route in
                        HikingHomeRouteCard(api: api, detailTransition: transition, navigate: { selected = $0 },
                            showMap: { selected = .route(route) }, route: route).profileCard()
                    }
                } else if preview?.isPublic == false {
                    ContentUnavailableView("主页未公开", systemImage: "lock",
                        description: Text("访客无法查看你的资料。可在编辑资料中开启公开主页。")).padding(.top, 160)
                }
                if failed || page?.nextCursor != nil {
                    Button(failed ? "暂时无法查看，轻点重试" : "加载更多") {
                        Task { await load(cursor: page?.nextCursor) }
                    }.disabled(busy).padding(.top, page == nil ? 170 : 0)
                }
                if busy { ProgressView().padding(.top, page == nil ? 180 : 0) }
            }.padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top).background(Color(uiColor: .systemGroupedBackground))
        .scrollEdgeEffectHidden(true, for: .top)
        .navigationTitle(preview == nil ? "发布者主页" : "主页预览")
        .navigationBarTitleDisplayMode(.inline).toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
            if let author = page?.profile, !author.isSelf, id != "demo" {
                ToolbarItem(placement: .topBarTrailing) {
                    CommunityReportButton(api: api, target: id).labelStyle(.iconOnly)
                }
            }
        }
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
            if !Task.isCancelled { failed = true; page = nil }
        }
    }
}
