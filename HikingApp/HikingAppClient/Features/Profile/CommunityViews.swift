import SwiftUI

struct CommunityMedal: Decodable {
    let slot: Int
    let title: String
    let threshold: Double
    let enabled: Bool
    static let defaults = [
        Self(slot: 0, title: "初上山野", threshold: 1, enabled: true),
        Self(slot: 1, title: "百里足迹", threshold: 100, enabled: true),
        Self(slot: 2, title: "云端行者", threshold: 10000, enabled: true)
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
                Text("推荐创作者").font(.headline).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(items, id: \.publicId) { author in
                            NavigationLink {
                                HikingUserPage(api: api, id: author.publicId, selectRoute: selectRoute)
                            } label: {
                                VStack {
                                    HikerAvatar(url: author.avatarUrl, size: 54)
                                    Text(author.nickname).lineLimit(1).font(.footnote.bold())
                                    Text("\(author.routeCount) 条线路").font(.caption).foregroundStyle(.secondary)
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
    @State private var notice: String?
    private struct Submission: Encodable {
        let target, category, reason: String
        let photo: String?
    }
    private struct Receipt: Decodable { let id: Int }

    var body: some View {
        Button {
            guard planning.api?.accountID != nil else { planning.signIn(); return }
            kind = photos == nil ? "profile" : "route"
            open = true
        } label: {
            Label(photos == nil ? "举报用户" : "举报线路或照片", systemImage: "flag")
        }
        .sheet(isPresented: $open) {
            NavigationStack {
                Form {
                    Picker("举报对象", selection: $kind) {
                        if let photos {
                            Text("线路").tag("route")
                            ForEach(photos.indices, id: \.self) { i in
                                Text("第 \(i+1) 张照片").tag(photos[i].uuidString.lowercased())
                            }
                        } else {
                            Text("主页").tag("profile")
                            Text("昵称").tag("nickname")
                            Text("头像").tag("avatar")
                            Text("简介").tag("bio")
                        }
                    }
                    TextField("请说明原因，最多 500 字", text: $reason, axis: .vertical).lineLimit(3...8)
                    Button("提交举报") {
                        busy = true
                        Task {
                            defer { busy = false }
                            let photo = UUID(uuidString: kind) == nil ? nil : kind
                            let body = Submission(target: target, category: photo == nil ? kind : "photo", reason: reason, photo: photo)
                            do {
                                let _: Receipt = try await api.send("reports/", method: "POST", body: body, authenticated: true)
                                reason = ""
                                notice = "举报已提交"
                            } catch { notice = "提交失败，请确认举报对象仍公开且不属于自己。" }
                        }
                    }.disabled(busy || reason.count > 500 || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .navigationTitle("举报").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { open = false }.disabled(busy) }
                .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("好") { if reason.isEmpty { open = false } }
                }
            }.interactiveDismissDisabled(busy)
        }
    }
}
