import SwiftUI

struct PlazaExploration<Dates: View>: View {
    let api: DestinationAPI
    let place: OutingPlace
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let visits: [PlazaVisit]
    @Binding var page: CGFloat
    @Binding var focus: Int?
    let sample: Bool
    @ViewBuilder var dateControl: () -> Dates
    let reload: () -> Void
    var parentVersion: String? = nil
    var timelineVisit: PlazaVisit? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(ChatRuntime.self) private var runtime
    @State private var team: String?
    @State private var editor: OutingPerson?
    @State private var room: ChatRoom?
    @State private var target: OutingPerson?
    @State private var message: String?
    @State private var fetched: HikingPublishedRoute?
    @State private var showTrail: String?
    @AppStorage("plaza.environment") private var vista = PlazaVista.ridge
    @State private var busy = false

    private var current: PlazaVisit? {
        if let timelineVisit { return visits.first { $0.id == timelineVisit.id } }
        guard let focus,visits.indices.contains(focus) else { return nil }
        return visits[focus]
    }
    private var available: [HikingPublishedRoute] { routes + [fetched].compactMap { $0 } }

    var body: some View {
        if timelineVisit == nil {
            NavigationStack { content }
        } else {
            content
        }
    }

    private var content: some View {
            Group {
                if timelineVisit != nil {
                    if let visit = current {
                        PlazaTimelineDetail(visit: visit, route: available.first { $0.versionId == visit.routeID },
                                            busy: busy, open: { showTrail = $0.versionId },
                                            activate: { activate(visit) })
                    } else {
                        ContentUnavailableView(L10n.ui("行程已更新"), systemImage: "calendar")
                    }
                } else {
                    game
                }
            }
            .toolbar(timelineVisit == nil ? .hidden : .visible, for: .navigationBar)
            .navigationDestination(item:$team) { id in
                HikingPlanDetailView(api:api,planID:id,onStart:planning.start,onSignIn:planning.signIn)
                    .onDisappear(perform:reload)
            }
            .navigationDestination(item:$showTrail) { id in
                if let route = available.first(where:{ $0.versionId == id }) {
                    HikingPublishedRouteView(api:api,initial:route,selectRoute:selectRoute)
                }
            }
            .navigationDestination(item:$room) { room in
                HikingChatConversation(roomID:room.id,outing:target).onDisappear(perform:reload)
            }
            .sheet(item:$editor) { person in
                NavigationStack {
                    OutingEditor(api:api,place:place,day:person.date,person:person,available:nil) { _ in reload() }
                }
            }
            .alert(L10n.ui("约伴"),isPresented:Binding(get:{ message != nil },set:{ if !$0 { message = nil } })) {
                Button(L10n.ui("知道了")) {}
            } message: { Text(message ?? "") }
            .task(id:current?.routeID) {
                guard !sample, let id = current?.routeID, !available.contains(where:{ $0.versionId == id }) else { return }
                let route = try? await api.routeVersion(id)
                if !Task.isCancelled { fetched = route }
            }
    }
    private var game: some View {
            ZStack(alignment:.top) {
                PlazaViewport(visits:visits,routes:available,page:$page,focus:$focus,open:{},
                              activate:activate,showRoute:{ route in
                                  if route.versionId == parentVersion { dismiss() }
                                  else { showTrail = route.versionId }
                              })
                    .ignoresSafeArea()
                HStack {
                    Button { if focus == nil { dismiss() } else { focus = nil } } label: {
                        Image(systemName:"chevron.left").font(.title3.bold()).frame(width:44,height:44)
                            .background(.regularMaterial,in:Circle())
                    }.accessibilityLabel(L10n.ui("返回")).accessibilityIdentifier("plaza.back")
                    Spacer()
                    if focus == nil { dateControl() }
                    Spacer()
                    if focus == nil {
                        Menu {
                            ForEach(PlazaVista.allCases,id:\.self) { choice in
                                Button {
                                    page = 0
                                    vista = choice
                                } label: {
                                    Label(L10n.ui(choice.rawValue),systemImage:choice == vista ? "checkmark" : choice.icon)
                                }.accessibilityIdentifier("vista."+choice.texture)
                            }
                        } label: {
                            Image(systemName:"pano.fill").accessibilityLabel(L10n.ui("切换场景")).font(.title3).frame(width:44,height:44)
                                .background(.regularMaterial,in:Circle())
                        }.accessibilityIdentifier("plaza.scenes")
                    } else { Color.clear.frame(width:44,height:44) }
                }.padding(.horizontal,16)
                if visits.isEmpty {
                    Text(L10n.ui("这段时间没有公开约伴")).padding().background(.regularMaterial,in:Capsule()).padding(.top,120)
                }
                if busy { ProgressView().padding().background(.regularMaterial,in:Circle()).padding(.top,120) }
            }
    }
    private func activate(_ visit: PlazaVisit) {
        guard !busy else { return }
        if sample { message = L10n.ui("本地演示，不会发送申请或邀请。"); return }
        if let t = visit.team { team = t.id;return }
        guard let p = visit.person else { return }
        if p.mine { editor = p;return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let response = try await api.outing("contact",.init(id:p.id))
                guard let token = response.token else { throw DestinationAPIError.response }
                target = p
                room = try await runtime.api.post("direct/",body:ChatDirectInput(contactToken:token))
            } catch { message = outingError(error) }
        }
    }
}
