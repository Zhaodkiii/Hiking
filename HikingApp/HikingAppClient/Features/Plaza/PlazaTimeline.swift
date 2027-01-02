import SwiftUI

private extension PlazaVisit {
    static let weekday = OutingClock.formatter("EEE")
    var departureText: String {
        let clock = team?.departure ?? person?.departure ?? ""
        return clock.isEmpty ? L10n.ui("待定") : String(clock.prefix(5))
    }

    var shortTime: String { Self.weekday.string(from: date) + " " + departureText }
    var lineup: [TrailLook?] { portraits ?? looks.map(Optional.some) }
}

// A horizontal list can still have visible columns after its enclosing page
// scrolls offscreen. Track both scroll axes before allocating a renderer.
private extension EnvironmentValues {
    @Entry var trailRowVisible = true
}

private struct TrailRowVisibility: ViewModifier {
    @State private var visible = false

    func body(content: Content) -> some View {
        content.environment(\.trailRowVisible, visible)
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    }
}

private struct LiveTrailCast: View {
    @Environment(\.trailRowVisible) private var rowVisible
    let cast: [TrailLook?]
    let height: CGFloat
    let seed: Int
    var detail = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var mounted = false

    var body: some View {
        let active = mounted && visible && rowVisible && phase == .active
        let animate = active && !reduceMotion
        let width = height * (0.70 + 0.47 * CGFloat(max(0, cast.count - 1)))
        ZStack {
            ForEach(Array(cast.enumerated()), id: \.offset) { i, look in
                let offset = CGFloat(i) - CGFloat(cast.count - 1) / 2
                ZStack {
                    Ellipse().fill(.black.opacity(0.09))
                        .frame(width: height * 0.39, height: height * 0.06)
                        .offset(y: height * 0.435)
                    if let look {
                        if active && reduceMotion {
                            StillTrailPortrait(look: look, height: height)
                        }
                    } else {
                        Image(systemName: "figure.hiking").font(.system(size: height * 0.54))
                            .foregroundStyle(.tertiary)
                    }
                }
                .offset(x: offset * height * 0.47)
            }
            if animate && cast.contains(where: { $0 != nil }) {
                TrailCastStage(cast: cast, seed: seed, detail: detail)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .frame(width: width - height * 0.16, height: height)
        .onAppear { mounted = true }
        .onDisappear { mounted = false }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .accessibilityHidden(true)
    }
}

private struct StillTrailPortrait: View {
    let look: TrailLook
    let height: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "figure.hiking").foregroundStyle(.secondary)
            }
        }.frame(width: height, height: height)
            .task(id: look) { image = PlazaScene.mapMarker(for: look, portrait: true) }
    }
}

private struct TrailFigures: View {
    let visit: PlazaVisit
    let height: CGFloat

    var body: some View {
        let cast = Array(visit.lineup.prefix(3))
        LiveTrailCast(cast: cast, height: cast.count == 3 ? height * 0.88 : height,
                      seed: visit.id.utf8.reduce(0) { ($0 + Int($1)) % 13 })
            .frame(height: height, alignment: .bottom)
    }
}

private struct TimelineStop: View {
    let visit: PlazaVisit
    let first, last: Bool

    private var path: some View {
        ZStack {
            Canvas { context, size in
                let w = size.width, y = size.height / 2
                var line = Path()
                line.move(to: CGPoint(x: first ? 9 : 0, y: y))
                line.addQuadCurve(to: CGPoint(x: w/2, y: y), control: CGPoint(x: w/4, y: y+5))
                if !last {
                    line.addQuadCurve(to: CGPoint(x: w, y: y), control: CGPoint(x: w*0.75, y: y-5))
                }
                context.stroke(line, with: .color(Color.green.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [4,4]))
            }
            Circle().fill(.background).strokeBorder(Color.outingGreen, lineWidth: 1.8)
                .frame(width: 10, height: 10)
            if first {
                Image(systemName: "flag.fill").font(.caption2).foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 7).offset(y: -5)
            }
        }.frame(height: 20)
    }

    var body: some View {
        VStack(spacing: 3) {
            TrailFigures(visit: visit, height: 76)
            path
            HStack(spacing: 4) {
                Text(visit.name).fontWeight(.semibold)
                if let team = visit.team {
                    Text("\(team.size)/\(team.capacity)").foregroundStyle(Color.outingGreen).fixedSize()
                } else if visit.person?.mine == true {
                    Text(L10n.ui("我")).foregroundStyle(Color.outingGreen).fixedSize()
                }
            }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.86).padding(.horizontal, 5)
            Text(visit.shortTime).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(visit.label + "，" + visit.time)
        .accessibilityHint(L10n.ui("查看出行详情"))
    }
}

struct EmptyTrailInvitation: View {
    let guest: Bool
    let look: TrailLook?
    var showTitle = true
    let action: () -> Void

    var body: some View {
        if showTitle {
            card
        } else {
            Button(action: action) { card }
                .buttonStyle(.plain)
                .accessibilityIdentifier(actionID)
        }
    }

    private var actionID: String { guest ? "timeline.login" : "place.create" }

    private var actionLabel: some View {
        HStack(spacing: 5) {
            if !guest { Image(systemName: "plus") }
            Text(guest ? L10n.ui("登录查看同行") : L10n.ui("发起约伴"))
        }
        .font(.subheadline.bold()).foregroundStyle(.white)
        .padding(.horizontal, 15).padding(.vertical, 8)
        .background(Color.outingGreen, in: Capsule())
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    private var card: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if showTitle {
                    Text(guest ? L10n.ui("暂无公开队伍") : L10n.ui("还没有公开约伴"))
                        .font(.headline)
                        .accessibilityIdentifier("timeline.empty")
                    Button(action: action) { actionLabel }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(actionID)
                } else {
                    actionLabel
                }
            }.padding(.vertical, 13)
            Spacer(minLength: 0)
            LiveTrailCast(cast: [look ?? TrailLook()], height: showTitle ? 98 : 84, seed: 0)
                .frame(width: 86)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: showTitle ? 114 : 96)
        .background {
            GeometryReader { bounds in
                Image("TrailMeadow").resizable().scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height, alignment: .bottom)
                    .accessibilityHidden(true)
            }.allowsHitTesting(false)
            LinearGradient(stops: [
                .init(color: Color(uiColor: .secondarySystemBackground), location: 0),
                .init(color: Color(uiColor: .secondarySystemBackground).opacity(0.94), location: 0.38),
                .init(color: .clear, location: 0.83)
            ], startPoint: .leading, endPoint: .trailing).allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .clipShape(.rect(cornerRadius: 20))
    }
}

struct PlazaTimeline<Create: View, Detail: View>: View {
    let visits: [PlazaVisit]
    let loading: Bool
    let error: String?
    let guest: Bool
    let retry: () -> Void
    @ViewBuilder var create: () -> Create
    @ViewBuilder var detail: (PlazaVisit) -> Detail

    @State private var all = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var summary: String {
        let teams = visits.filter { $0.team != nil }.count
        return guest && visits.count == teams ? L10n.ui("{1} 支队伍", "\(teams)") : L10n.ui("{1} 支队伍 · {2} 人", "\(teams)", "\(visits.count-teams)")
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                if !visits.isEmpty {
                    Button { all = true } label: {
                        HStack(spacing: 6) {
                            Text(summary)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }.font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityIdentifier("timeline.all")
                }
                Spacer(minLength: 8)
                create()
            }.padding(.horizontal, 11)
            if loading && visits.isEmpty {
                ProgressView().frame(height: 90)
            } else if let error {
                Button(error + L10n.ui(" · 重试"), action: retry).frame(minHeight: 70)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(visits.enumerated()), id: \.element.id) { i, visit in
                            NavigationLink { detail(visit) } label: {
                                TimelineStop(visit: visit, first: i == 0, last: i == visits.count-1)
                            }
                            .buttonStyle(.plain)
                            .containerRelativeFrame(.horizontal) { width, _ in
                                min(192, max(typeSize.isAccessibilitySize ? 165 : 112, width/3.15))
                            }
                            .accessibilityIdentifier("timeline.select.\(i)")
                        }
                    }.scrollTargetLayout()
                }
                .scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
                .modifier(TrailRowVisibility())
                .id(visits.first?.id)
            }
        }
        .navigationDestination(isPresented: $all) {
            TimelineDirectory(visits: visits, detail: detail)
        }
    }
}

private struct TimelineDirectory<Detail: View>: View {
    let visits: [PlazaVisit]
    let detail: (PlazaVisit) -> Detail
    @State private var filter = 0

    var body: some View {
        let visible = visits.filter { filter == 0 || ($0.team != nil ? filter == 1 : filter == 2) }
        let groups = Dictionary(grouping: visible, by: { OutingClock.calendar.startOfDay(for: $0.date) })
        VStack(spacing: 0) {
            Picker(L10n.ui("同行类型"), selection: $filter) {
                Text(L10n.ui("全部")).tag(0)
                Text(L10n.ui("队伍")).tag(1)
                Text(L10n.ui("单人")).tag(2)
            }.pickerStyle(.segmented).padding(.horizontal, 19).padding(.vertical, 8)
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if visible.isEmpty {
                    ContentUnavailableView(L10n.ui("暂无相关出行"), systemImage: "figure.hiking")
                }
                ForEach(groups.keys.sorted(), id: \.self) { day in
                    Text(OutingClock.label.string(from: day)).font(.headline)
                        .padding(.top, 25).padding(.bottom, 4)
                    ForEach(groups[day] ?? []) { visit in
                        NavigationLink { detail(visit) } label: {
                            HStack(spacing: 12) {
                                TrailFigures(visit: visit, height: 57).frame(width: 76)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(visit.name).font(.headline).lineLimit(2)
                                    Text([visit.departureText,
                                          visit.trail].compactMap { $0 }.joined(separator: " · "))
                                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Text(visit.team.map { "\($0.size)/\($0.capacity)" } ?? L10n.ui("单人"))
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.outingGreen)
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }.padding(.vertical, 10).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("timeline.row." + visit.id)
                        Divider().padding(.leading, 88)
                    }
                }
            }.padding(.horizontal, 19)
            }
        }.navigationTitle(L10n.ui("全部同行")).navigationBarTitleDisplayMode(.inline)
    }
}

struct PlazaTimelineDetail: View {
    let visit: PlazaVisit
    let route: HikingPublishedRoute?
    let busy: Bool
    let open: (HikingPublishedRoute) -> Void
    let activate: () -> Void

    private var status: String {
        if let team = visit.team {
            let remaining = team.capacity - team.size
            return L10n.ui("{1}/{2} 人  ·  ", "\(team.size)", "\(team.capacity)") + (remaining > 0 ? L10n.ui("余 {1} 位", "\(remaining)") : L10n.ui("已满员"))
        }
        return L10n.ui("单人前往") + (visit.person?.invites == true ? L10n.ui("  ·  接受邀约") : "")
    }

    private var lineup: some View {
        let height: CGFloat = visit.team == nil ? 211 : (visit.lineup.count == 3 ? 166 : 150)
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 11) {
                ForEach(Array(visit.lineup.enumerated()), id: \.offset) { index, look in
                    VStack(spacing: 5) {
                        LiveTrailCast(cast: [look], height: height, seed: index * 5, detail: true)
                        Text(index == 0 && (visit.team?.member == true || visit.person?.mine == true)
                             ? L10n.ui("我 · ") + (look?.specialty ?? L10n.ui("未设置")) : look?.specialty ?? L10n.ui("未公开"))
                            .font(.caption.weight(.medium)).foregroundStyle(Color.outingGreen)
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(.background, in: Capsule())
                    }
                }
            }.padding(.horizontal, 18)
        }
        .modifier(TrailRowVisibility())
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .defaultScrollAnchor(.center, for: .alignment)
        .padding(.vertical, 22)
        .background(LinearGradient(colors: [.clear, Color.green.opacity(0.12)], startPoint: .top, endPoint: .bottom))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                lineup
                VStack(alignment: .leading, spacing: 17) {
                    Text(visit.name).font(.title.bold())
                    Text(status).font(.subheadline.weight(.medium)).foregroundStyle(Color.outingGreen).padding(.top, -10)
                    if let note = visit.person?.note, !note.isEmpty { Text(note).font(.body) }
                    Divider()
                    Label(visit.time, systemImage: "calendar")
                    if let area = visit.team?.area, !area.isEmpty { Label(area, systemImage: "mappin.and.ellipse") }
                    Divider()
                    Text(L10n.ui("计划线路")).font(.headline)
                    if let route {
                        Button { open(route) } label: {
                            HStack(spacing: 14) {
                                HikingTrailThumbnail(geometry: route.geometry, size: CGSize(width: 95, height: 70),
                                                     background: Color.green.opacity(0.1))
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(route.title).font(.headline)
                                    Text("\(route.distanceM/1000,specifier:"%.1f") km")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("timeline.route")
                    } else {
                        Text(visit.trail ?? L10n.ui("未指定线路")).foregroundStyle(.secondary)
                    }
                }.padding(22)
            }
        }
        .navigationTitle(visit.team == nil ? L10n.ui("同行详情") : L10n.ui("队伍详情"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button(action: activate) {
                Text(busy ? L10n.ui("正在连接…") : visit.action).font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.outingGreen, in: Capsule())
            }.disabled(busy).accessibilityIdentifier("plaza.action")
                .padding(.horizontal, 21).padding(.vertical, 12).background(.background)
        }.tint(.outingGreen)
    }
}
