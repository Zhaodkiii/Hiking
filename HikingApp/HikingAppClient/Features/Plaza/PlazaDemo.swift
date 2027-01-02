#if DEBUG
import SwiftUI
import CoreLocation

// Keep demo actions local while exposing the same feedback that real views send.
@MainActor @Observable
private final class PlazaDemoFeedback: NotificationClient {
    var notice: NotificationIntent?
    func publish(_ intent: NotificationIntent) { notice = intent }
}

/// Local fixtures only, isolated from authenticated application services.
struct PlazaDemo: View {
    static let castStudy = ProcessInfo.processInfo.arguments.contains("-plaza-test") && ProcessInfo.processInfo.arguments.contains("-cast-study")
    static let soloIndex = ["Carl","Russell","Dug","Kevin"].firstIndex(where: ProcessInfo.processInfo.arguments.contains) ?? 1
    private let api: DestinationAPI
    private let place = OutingPlace(id:"lake",name:"大明湖")
    private let destination = try! JSONDecoder().decode(HikingDestination.self,from:Data("""
    {"id":"lake","name":"大明湖","regionCode":"CN-SD-JN","centerLon":117.021,"centerLat":36.675,"aliases":[],"status":"published","revision":1,"publishedRouteCount":9,"summary":"从湖边出发，沿柳荫和栈道看湖景。此页为本地演示。"}
    """.utf8))
    private let visits: [PlazaVisit]
    private let routes: [HikingPublishedRoute]
    @State private var allRoutes = false
    @State private var feedback = PlazaDemoFeedback()
    @State private var page: CGFloat = 0
    @State private var focus: Int?
    @State private var runtime: ChatRuntime
    private let flags = ProcessInfo.processInfo.arguments

    init() {
        let url = URL(string:"https://plaza.example.invalid")!
        let tokens = AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:url,keychainService:"Plaza.Demo")
        api = DestinationAPI(baseURL:url,accountID:flags.contains("-empty-week") ? 999 : nil,tokens:tokens)
        _runtime = State(initialValue:ChatRuntime(api:api,store:try? ChatStore(directory:nil)))
        _focus = State(initialValue:flags.contains("-solo") ? 1 : flags.contains("-team") ? 0 : nil)
        let points = (0...90).map { i -> CLLocationCoordinate2D in
            let a = Double(i)*Double.pi/45
            let t = 1+0.08*cos(a*4)+0.04*sin(a*9)
            return .init(latitude:36.675+t*0.005*sin(a),longitude:117.021+t*0.009*cos(a))
        }
        routes = ["环湖线","湖畔林荫道","北岸漫步线","柳堤晨走","湖西短线","荷塘摄影线","东岸栈道","湖心观景线","南岸慢行"].enumerated().map { i,title in
            let length = [6800,5300,4200,3100,2900,4100,3600,2200,2800][i]
            let seconds = [7200,5400,3600,3300,2700,3600,3000,2400,2700][i]
            let json = """
            {"id":"\(i)","versionId":"v\(i)","versionNo":1,"title":"\(title)","difficulty":"easy","distanceM":\(length),"estimatedDurationS":\(seconds),"coverage":"complete","demo":true}
            """
            let route = try! JSONDecoder().decode(HikingPublishedRoute.self,from:Data(json.utf8))
            return route.replacingGeometry(.preview([Array(points.prefix([91,42,67,36,41,52,39,30,32][i]))]))
        }
        let mine = flags.contains("-my-outings")
        var entries = [PlazaVisit]()
        for i in 0..<6 {
            let date = OutingClock.add(flags.contains("-route-outings") ? 29 + i : i + 1, to: OutingClock.today)
            let day = OutingClock.wire.string(from:date)
            var team = OutingData.Listing(id:"team\(i)",title:Self.castStudy ? "飞屋探险队" : ["湖畔摄影","柳下晨走","赏花小队"][i%3],departure:"07:30",
                routeTitle:"环湖线",day:day,area:"南门集合",routeId:"v0",size:Self.castStudy ? 4 : 3+i%2,capacity:5,member:mine,pending:false)
            let cast: [TrailLook] = (0..<team.size).map { slot in
                var look = TrailLook.presets[slot]
                if i > 0 && !Self.castStudy {
                    look.coat = (look.coat + i) % TrailLook.palette.count
                    look.hat = (look.hat + i) % 3
                    look.gear = (look.gear + i) % 4
                }
                return look
            }
            team.memberLooks = cast
            let person = OutingPerson(id:"solo\(i)",day:day,name:Self.castStudy ? ["卡尔","小罗","道格","凯文"][Self.soloIndex] : ["小林","阿远","小禾"][i%3],destinationId:"lake",
                destination:"大明湖",note:"北门集合，边走边拍",routeId:"v2",route:"北岸漫步线",departure:"16:30",avatarUrl:nil,
                mine:mine,invites:true,visible:true,revision:1)
            if mine {
                let data = OutingData(days: [], teams: [team], people: [person], routes: [])
                entries += PlazaVisit.entries(data, start: date, mine: TrailLook.local(api))
                continue
            }
            entries.append(PlazaVisit(team:team,date:date,looks:cast,specialties:Self.castStudy ? ["探路","带队","追踪","观察"] : Array(["带队","摄影","识路","跟拍"].prefix(team.size))))
            entries.append(PlazaVisit(person:person,date:date,looks:[TrailLook.presets[(3+i)%4]],specialties:Self.castStudy ? [["带队","观察","追踪","探路"][Self.soloIndex]] : [TrailLook.presets[(3+i)%4].specialty]))
        }
        visits = flags.contains("-empty-week") ? [] : (flags.contains("-few") ? Array(entries.prefix(2)) : entries)
    }

    var body: some View {
        Group {
            if flags.contains("-route-outings") {
                NavigationStack {
                    ScrollView {
                        PlazaWindow(api: api, place: place, routes: [routes[0]], selectRoute: nil,
                                    sample: visits, routeVersion: routes[0].versionId, overview: {
                            HikingRouteDetailContent(route: routes[0], api: api).overview(hasHeader: true)
                        })
                    }
                }
            } else if flags.contains("-wardrobe") {
                NavigationStack { TrailWardrobe(api:nil) }
            } else if !flags.contains("-team") && !flags.contains("-solo") {
                NavigationStack {
                    HikingDestinationDetailContent(api:api,destination:destination,relation:.constant(.all),
                        refreshID:UUID(),region:"济南 · 历下区",cachedAt:nil,detailError:nil,routes:routes,
                        cachedRoutes:nil,routeError:nil,loading:false,selectRoute:nil,showAll:{_,_ in allRoutes = true},
                        retryDetail:{},retryRoutes:{},sampleVisits:visits,openSample:!flags.contains("-preview"))
                        .navigationDestination(isPresented:$allRoutes) {
                            List(routes) { route in
                                Text(route.title)
                            }.navigationTitle(L10n.ui("示意线路"))
                        }
                }
            } else {
                PlazaExploration(api:api,place:place,routes:routes,selectRoute:nil,visits:visits,page:$page,
                    focus:$focus,sample:true,dateControl:{
                        Text(L10n.ui("未来 7 天 ⌄")).font(.headline).padding(.horizontal,20).frame(height:44)
                            .background(.regularMaterial,in:Capsule())
                    },reload:{})
            }
        }.environment(runtime).tint(.outingGreen)
            .environment(\.appFeedback, AppFeedback(client: feedback))
            .alert(feedback.notice?.title ?? L10n.ui("本地演示"),
                   isPresented: Binding(get: { feedback.notice != nil }, set: { if !$0 { feedback.notice = nil } })) {
                Button(L10n.ui("确定"), role: .cancel) { feedback.notice = nil }
            } message: { Text(feedback.notice?.message ?? "") }
    }
}
#endif
