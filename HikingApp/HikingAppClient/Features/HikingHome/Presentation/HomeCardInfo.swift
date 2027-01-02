import SwiftUI

extension EnvironmentValues {
    @Entry var homeStatsViewport: CGRect = .zero
    @Entry var homeStatsEnabled = false
}

struct HomeStatsVisibility: ViewModifier {
    let api: DestinationAPI
    let card: HomeCardID
    let enabled: Bool
    @Binding var stats: HomeCardStats?
    var fetch: HomeStatsReader.Fetch?
    @Environment(\.homeStatsViewport) private var viewport
    @Environment(\.homeStatsEnabled) private var active
    @State private var visible = false

    func body(content: Content) -> some View {
        let key = HomeStatsReader.Key(scope: .init(api), card: card)
        let viewport = self.viewport
        return content
            .onGeometryChange(for: Bool.self) { proxy in
                guard !viewport.isEmpty, let scroll = proxy.bounds(of: .scrollView) else { return false }
                let frame = proxy.frame(in: .global)
                let window = scroll.offsetBy(dx: frame.minX, dy: frame.minY).intersection(viewport)
                return frame.intersection(window).height >= 32
            } action: { visible = $0 }
            .onChange(of: key) { stats = nil }
            .task(id: enabled && active && visible ? key : nil) {
                guard enabled, active, visible, UUID(uuidString: card.id) != nil,
                      api.cloudAllowed(), HikingDiscoveryReader.intent != .localOnly else { return }
                do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                let result = await HomeStatsReader.shared.read(key, fetch: fetch ?? api.homeStats)
                if !Task.isCancelled { stats = result }
            }
    }
}

struct HomeCoverControl: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.title3).foregroundStyle(Color.primary)
            .frame(width: 44, height: 44)
            .background(.regularMaterial, in: Circle())
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

struct HomeCardInfo: View {
    let api: DestinationAPI
    let card: HomeCardID
    @Binding var stats: HomeCardStats?
    var route: HikingPublishedRoute?
    @Environment(\.appFeedback) private var feedback
    @State private var voting = false

    private var grades: [HikingRouteDifficulty] {
        let keys = route.map { [$0.difficulty] } ?? stats?.difficulties ?? []
        return HikingRouteDifficulty.allCases.filter { keys.contains($0.rawValue) }
    }
    private var details: String {
        var parts: [String] = []
        if let first = grades.first, let last = grades.last {
            parts.append(first == last ? first.title : L10n.ui("{1}至{2}", first.title, last.title))
        }
        if let route {
            parts.append(route.homeMapLabel)
            if let duration = route.estimatedDurationS, duration > 0 {
                parts.append(L10n.ui("预计 ") + Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
            }
        } else if let min = stats?.minDistanceM, let max = stats?.maxDistanceM {
            func km(_ m: Double) -> String { (m / 1000).formatted(.number.precision(.fractionLength(1))) }
            parts.append((km(min) == km(max) ? km(min) : km(min) + "–" + km(max)) + " km")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    rating
                    if showsRating && !details.isEmpty { Text("·") }
                    metrics
                }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 5) { rating; metrics }
            }
            if let stats, stats.liveCount > 0 || stats.activityCount > 0 {
                HStack(spacing: 8) {
                    HStack(spacing: -5) {
                        ForEach([Color.yellow, .orange, .mint].indices, id: \.self) { index in
                            Image(systemName: "person").font(.caption2).foregroundStyle(.primary)
                                .frame(width: 21, height: 21)
                                .background([Color.yellow, .orange, .mint][index].opacity(0.24), in: Circle())
                                .overlay { Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1) }
                        }
                    }.accessibilityHidden(true)
                    Text(card.kind == "destination" ? L10n.ui("{1} 人正在现场", "\(stats.liveCount)")
                         : L10n.ui("{1} 条新动态", "\(stats.activityCount)"))
                }
            }
        }.font(.subheadline).foregroundStyle(.secondary)
    }

    @ViewBuilder private var metrics: some View {
        if !details.isEmpty {
            HStack(spacing: 5) {
                if let grade = grades.last {
                    switch grade {
                    case .easy: Image(systemName: "circle.fill").foregroundStyle(.green)
                    case .moderate: Image(systemName: "square.fill").foregroundStyle(.yellow)
                    case .hard: Image(systemName: "triangle.fill").foregroundStyle(.orange)
                    case .expert: Image(systemName: "diamond.fill").foregroundStyle(.red)
                    }
                }
                Text(details)
            }
        }
    }

    private var showsRating: Bool {
        stats != nil && (stats?.rating != nil || api.accountID != nil)
    }

    @ViewBuilder private var rating: some View {
        if showsRating {
            Menu {
                ForEach((1...5).reversed(), id: \.self) { stars in
                    Button(String(repeating: "★", count: stars)) {
                        Task { await vote(stars) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if let value = stats?.rating, let count = stats?.ratingCount {
                        Image(systemName: "star.fill")
                        Text("\(value.formatted(.number.precision(.fractionLength(1)))) (\(count))")
                    } else {
                        Image(systemName: "star")
                        Text(L10n.ui("评分"))
                    }
                }
            }.buttonStyle(.plain).disabled(voting || api.accountID == nil)
        }
    }

    private func vote(_ stars: Int) async {
        guard !voting, let original = stats else { return }
        voting = true
        defer { voting = false }
        do {
            let result = try await api.rateHomeCard(card, stars: stars)
            guard stats?.card == original.card else { return }
            stats = HomeStatsReader.shared.apply(result, to: original, scope: .init(api))
        } catch {
            feedback.error(error.localizedDescription, title: L10n.ui("评分"), source: "home.rating")
        }
    }
}
