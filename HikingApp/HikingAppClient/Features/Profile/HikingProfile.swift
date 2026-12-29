import SwiftUI

struct Hiker: Decodable {
    let verified: Bool?
    let publicId, nickname, bio: String
    let avatarUrl: String?
    var avatarLook: TrailLook? = nil
    var hasCustomAvatar: Bool? = nil
    let isSelf, isPublic: Bool
    var following: Bool
    var followsMe: Bool? = nil
    var isMutual: Bool? = nil
    var relationRevision: Int? = nil
    var contactId: String? = nil
    let routeCount: Int
}

struct HikingYear: Decodable {
    let year, count: Int
    var activityIds: [UUID]? = nil

    func includingImports(_ records: [HikingSavedRecord]) -> Self {
        guard let activityIds, months.count == 12 else { return self }
        let counted = Set(activityIds)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var totals = months, climbs = ascent, duration = seconds, number = count
        for record in records where record.importedHistory {
            guard let id = UUID(uuidString: record.id), !counted.contains(id),
                  calendar.component(.year, from: record.startedAt) == year else { continue }
            totals[calendar.component(.month, from: record.startedAt) - 1] += record.distanceMeters
            climbs += record.ascentMeters
            duration += Double(record.seconds)
            number += 1
        }
        return Self(year: year, count: number, months: totals, ascent: climbs, seconds: duration)
    }
    let months: [Double]
    let ascent, seconds: Double
    var kilometers: Double { months.reduce(0, +) / 1000 }
}

struct MyHikingProfile: Decodable {
    let medals: [CommunityMedal]?
    let visible: Bool?
    var rules: [CommunityMedal] { (medals ?? CommunityMedal.defaults).filter(\.enabled) }
    let profile: Hiker
    let annual: HikingYear
    let followingCount, followerCount: Int
}

struct HikingAuthorPage: Decodable {
    var profile: Hiker
    var items: [HikingPublishedRoute]
    var nextCursor: String?
    var photoCount: Int?
}

struct HikingPublisher: Decodable {
    var profile: Hiker?
    let updated: String
}

struct HikerEdit: Encodable {
    var nickname, bio: String
    var isPublic: Bool
}

extension DestinationAPI {
    func profileData<T: Decodable>(_ path: String, cursor: String? = nil) async throws -> T {
        try await send(path, method: "GET", query: ["cursor": cursor],
                       body: nil as String?, authenticated: accountID != nil)
    }
}

extension View {
    func profileCard() -> some View {
        padding(16).background(Color(uiColor: .secondarySystemGroupedBackground),
                               in: RoundedRectangle(cornerRadius: 22)).padding(.horizontal, 16)
    }
}

struct HikerAvatar: View {
    @Environment(\.destinationAPI) private var api
    var mine: Bool = false
    private var owner: AvatarUploadPreview.Scope? {
        guard mine, let api, let id = api.accountID else { return nil }
        return .init(server: api.baseURL, owner: id)
    }
    let url: String?
    let size: CGFloat
    var look: TrailLook? = nil
    var body: some View {
        Image("TrailPortrait").resizable().scaledToFill()
            .overlay { AvatarPhoto(url: url, owner: owner, look:look) }
            .frame(width: size, height: size).clipShape(Circle())
    }
}

struct HikerHeader<Action: View>: View {
    let profile: Hiker?
    var counts: MyHikingProfile?
    var compact = false
    var localName: String?
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image("TrailSky").resizable().frame(height: compact ? 145 : 181).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom) {
                    HikerAvatar(mine: profile?.isSelf == true, url: profile?.avatarUrl, size: compact ? 60 : 76, look:profile?.avatarLook)
                        .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 3))
                    Spacer()
                    action().buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline.bold())
                }.padding(.top, compact ? -31 : -39)
                ViewThatFits(in: .horizontal) {
                    HStack { name.fixedSize(); Spacer(); totals.fixedSize() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading) { name; totals }
                }
                if !compact && counts != nil && profile?.bio.isEmpty == true {
                    Text(profile?.isPublic == true ? L10n.ui("已公开 ") + String(profile?.routeCount ?? 0) + L10n.ui(" 条线路") : L10n.ui("主页仅自己可见")).font(.subheadline).foregroundStyle(.secondary)
                } else if let profile, !profile.bio.isEmpty {
                    Text(profile.bio).font(.subheadline).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 20).padding(.bottom, 18)
        }.background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var name: some View {
        HStack {
            Text(profile?.nickname ?? localName ?? L10n.ui("我的")).font(.title2.bold())
            if profile?.verified == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue).accessibilityLabel(L10n.ui("认证创作者")) }
        }
    }
    @ViewBuilder private var totals: some View {
        if let counts {
            HStack(spacing: 5) {
                Text(String(counts.followingCount)).bold()
                Text(L10n.ui("关注")).foregroundStyle(.secondary).padding(.trailing, 8)
                Text(String(counts.followerCount)).bold()
                Text(L10n.ui("粉丝")).foregroundStyle(.secondary)
            }.font(.subheadline)
        }
    }
}

extension Color {
    static let hikingPine = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.53, green: 0.86, blue: 0.73, alpha: 1)
        : UIColor(red: 0.05, green: 0.38, blue: 0.29, alpha: 1)
    })
}
