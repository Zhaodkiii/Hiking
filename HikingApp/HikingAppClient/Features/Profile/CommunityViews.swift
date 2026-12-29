import SwiftUI

struct CommunityMedal: Decodable {
    let slot: Int
    let title: String
    let threshold: Double
    let enabled: Bool
    static let defaults = [
        Self(slot: 0, title: L10n.ui("初上山野"), threshold: 1, enabled: true),
        Self(slot: 1, title: L10n.ui("百里足迹"), threshold: 100, enabled: true),
        Self(slot: 2, title: L10n.ui("云端行者"), threshold: 10000, enabled: true)
    ]
}

struct RecommendedHikers: View {
    let api: DestinationAPI
    let selectRoute: (HikingPublishedRoute) -> Void
    @State private var items: [Hiker] = []
    private struct Page: Decodable { let items: [Hiker] }

    var body: some View {
        VStack(alignment: .leading) {
            if !items.isEmpty {
                Text(L10n.ui("推荐创作者")).font(.headline).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(items, id: \.publicId) { author in
                            NavigationLink {
                                HikingUserPage(api: api, id: author.publicId, selectRoute: selectRoute)
                            } label: {
                                VStack {
                                    HikerAvatar(url: author.avatarUrl, size: 54, look: author.avatarLook)
                                    Text(author.nickname).lineLimit(1).font(.footnote.bold())
                                    Text(L10n.ui("{1} 条线路", "\(author.routeCount)")).font(.caption).foregroundStyle(.secondary)
                                }.frame(width: 94)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 16)
                }
            }
        }.task {
            let page: Page? = try? await api.profileData("creators/recommended/")
            if !Task.isCancelled { items = page?.items ?? [] }
        }
    }
}

struct CommunityReportButton: View {
    let api: DestinationAPI
    let target: String
    var photos: [UUID]?
    @Environment(\.hikingPlanningActions) private var planning
    @State private var open = false
    @State private var reason = ""
    @State private var kind = ""
    @State private var busy = false
    @Environment(\.appFeedback) private var feedback
    @State private var submissionError: String?
    private struct Submission: Encodable {
        let target, category, reason: String
        let photo: String?
    }
    private struct Receipt: Decodable { let id: Int }

    var body: some View {
        Button {
            guard planning.api?.accountID != nil else { planning.signIn(); return }
            submissionError = nil
            kind = photos == nil ? "profile" : "route"
            open = true
        } label: {
            Label(photos == nil ? L10n.ui("举报用户") : L10n.ui("举报线路或照片"), systemImage: "flag")
        }
        .sheet(isPresented: $open) {
            NavigationStack {
                Form {
                    Picker(L10n.ui("举报对象"), selection: $kind) {
                        if let photos {
                            Text(L10n.ui("线路")).tag("route")
                            ForEach(photos.indices, id: \.self) { i in
                                Text(L10n.ui("第 {1} 张照片", "\(i+1)")).tag(photos[i].uuidString.lowercased())
                            }
                        } else {
                            Text(L10n.ui("主页")).tag("profile")
                            Text(L10n.ui("昵称")).tag("nickname")
                            Text(L10n.ui("头像")).tag("avatar")
                            Text(L10n.ui("简介")).tag("bio")
                        }
                    }
                    TextField(L10n.ui("请说明原因，最多 500 字"), text: $reason, axis: .vertical).lineLimit(3...8)
                    if let submissionError { Text(submissionError).foregroundStyle(.red) }
                    Button(L10n.ui("提交举报")) {
                        submissionError = nil
                        busy = true
                        Task {
                            defer { busy = false }
                            let photo = UUID(uuidString: kind) == nil ? nil : kind
                            let body = Submission(target: target, category: photo == nil ? kind : "photo", reason: reason, photo: photo)
                            do {
                                let _: Receipt = try await api.send("reports/", method: "POST", body: body, authenticated: true)
                                reason = ""
                                open = false
                                feedback.success(L10n.ui("举报已提交"), source: "profile.report")
                            } catch { submissionError = L10n.ui("提交失败，请确认举报对象仍公开且不属于自己。") }
                        }
                    }.disabled(busy || reason.count > 500 || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .navigationTitle(L10n.ui("举报")).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(L10n.ui("取消")) { open = false }.disabled(busy) }
            }.interactiveDismissDisabled(busy)
        }
    }
}
