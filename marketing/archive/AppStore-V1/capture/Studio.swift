import MapKit
import SwiftUI
import CoreLocation
@testable import HikingApp
@main struct StudioApp:App {
 var body:some Scene { WindowGroup { Fixture().preferredColorScheme(.light) } }
}
let en = ProcessInfo.processInfo.arguments.contains("-english")
final class TestFix: CLLocationManager {
 override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
 override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
 override func startUpdatingLocation(){}
 override func startUpdatingHeading(){}
}
struct Fixture: View {
    static let castStudy = ProcessInfo.processInfo.arguments.contains("-plaza-test") && ProcessInfo.processInfo.arguments.contains("-cast-study")
    static let soloIndex = ["Carl","Russell","Dug","Kevin"].firstIndex(where: ProcessInfo.processInfo.arguments.contains) ?? 1
    private let api: DestinationAPI
    private let place = OutingPlace(id:"lake",name:en ? "Daming Lake":"大明湖")
    private let destination = try! JSONDecoder().decode(HikingDestination.self,from:Data("""
    {"id":"lake","name":"\(en ? "Daming Lake":"大明湖")","regionCode":"CN-SD-JN","centerLon":117.021,"centerLat":36.675,"aliases":[],"status":"published","revision":1,"publishedRouteCount":9,"summary":"\(en ? "Follow the willow-lined shore around the lake.":"从湖边出发，沿柳荫和栈道看湖景。")"}
    """.utf8))
    private let visits: [PlazaVisit]
    private let routes: [HikingPublishedRoute]
    @State private var allRoutes = false
    @State private var page: CGFloat = 0
    @State private var focus: Int?
    @State private var runtime: ChatRuntime
    private let flags = ProcessInfo.processInfo.arguments

    init() {
        let url = URL(string:"https://plaza.example.invalid")!
        let tokens = AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:url,keychainService:"Plaza.Demo")
        api = DestinationAPI(baseURL:url,accountID:nil,tokens:tokens)
        _runtime = State(initialValue:ChatRuntime(api:api,store:try? ChatStore(directory:nil)))
        _focus = State(initialValue:flags.contains("-solo") ? 1 : flags.contains("-team") ? 0 : nil)
        let points = (0...90).map { i -> CLLocationCoordinate2D in
            let a = Double(i)*Double.pi/45
            let t = 1+0.08*cos(a*4)+0.04*sin(a*9)
            return .init(latitude:36.675+t*0.005*sin(a),longitude:117.021+t*0.009*cos(a))
        }
        routes = (en ? ["Lake Loop","Lake Path","North Shore","Willow Walk","West Loop","Lotus Trail","East Bank","Vista Trail","South Loop"]:["环湖线","湖畔林荫道","北岸漫步线","柳堤晨走","湖西短线","荷塘摄影线","东岸栈道","湖心观景线","南岸慢行"]).enumerated().map { i,title in
            let length = [6800,5300,4200,3100,2900,4100,3600,2200,2800][i]
            let seconds = [7200,5400,3600,3300,2700,3600,3000,2400,2700][i]
            let json = """
            {"id":"\(i)","versionId":"v\(i)","versionNo":1,"title":"\(title)","difficulty":"easy","distanceM":\(length),"estimatedDurationS":\(seconds),"coverage":"complete","demo":false,"routeType":"loop","ascentM":48}
            """
            var route = try! JSONDecoder().decode(HikingPublishedRoute.self,from:Data(json.utf8))
            route.destinationName = en ? "Daming Lake":"大明湖"
            route.elevationProfile = [(0...90).map { k in let a = Double(k); return HikingPublishedRoute.ElevationSample(distanceM: a*6800/90, altitudeM: 43+12*sin(a*0.08)+4*cos(a*0.22)+2*sin(a*0.4)) }]
            return route.replacingGeometry(.preview([Array(points.prefix([91,42,67,36,41,52,39,30,32][i]))]))
        }
        let mine = flags.contains("-my-outings")
        var entries = [PlazaVisit]()
        for i in 0..<6 {
            let date = OutingClock.add(i+1,to:OutingClock.today)
            let day = OutingClock.wire.string(from:date)
            var team = OutingData.Listing(id:"team\(i)",title:en ? ["Daybreak","Trail Club","Photo Walk"][i%3] : ["湖畔摄影","柳下晨走","赏花小队"][i%3],departure:"07:30",
                routeTitle:en ? "Lake Loop":"环湖线",day:day,area:en ? "South Gate":"南门集合",routeId:"v0",size:Self.castStudy ? 4 : 3+i%2,capacity:5,member:mine,pending:false)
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
            let person = OutingPerson(id:"solo\(i)",day:day,name:Self.castStudy ? ["卡尔","小罗","道格","凯文"][Self.soloIndex] : (en ? ["Sam","Alex","Mia"]:["小林","阿远","小禾"])[i%3],destinationId:"lake",
                destination:"大明湖",note:en ? "Meet at the north gate":"北门集合，边走边拍",routeId:"v2",route:en ? "North Shore":"北岸漫步线",departure:"16:30",avatarUrl:nil,
                mine:mine,invites:true,visible:true,revision:1)
            if mine {
                let data = OutingData(days: [], teams: [team], people: [person], routes: [])
                entries += PlazaVisit.entries(data, start: date, mine: TrailLook.local(api))
                continue
            }
            entries.append(PlazaVisit(team:team,date:date,looks:cast,specialties:Self.castStudy ? ["探路","带队","追踪","观察"] : Array((en ? ["Guide","Photo","Scout","Video"]:["带队","摄影","识路","跟拍"]).prefix(team.size))))
            entries.append(PlazaVisit(person:person,date:date,looks:[TrailLook.presets[(3+i)%4]],specialties:Self.castStudy ? [["带队","观察","追踪","探路"][Self.soloIndex]] : [TrailLook.presets[(3+i)%4].specialty]))
        }
        visits = flags.contains("-few") ? Array(entries.prefix(2)) : entries
    }

 @State var current="trail"
 @State var day:Date?
 @State var manager=TestFix()
 @State var session:HikingRecordingSession?
 var trail:some View{
   let r=routes[0]
   let c=HikingRouteDetailContent(route:r,api:api)
   return NavigationStack{
    ScrollView{
     VStack(alignment:.leading,spacing:0){
      PlazaWindow(api:api,place:place,routes:routes,selectRoute:nil,sample:visits,routeVersion:r.versionId,selectedDate:$day)
      c.overview(hasHeader:true,invite:{})
      c.track
     }
    }.ignoresSafeArea(.container,edges:.top)
   }
 }
 var body:some View{
   Group{
    switch current{
    case "trail": trail
    case "place": NavigationStack { HikingDestinationDetailContent(api:api,destination:destination,relation:.constant(.all),refreshID:UUID(),region:en ? "Jinan":"济南 · 历下区",cachedAt:nil,detailError:nil,routes:routes,cachedRoutes:nil,routeError:nil,loading:false,selectRoute:nil,showAll:{_,_ in},retryDetail:{},retryRoutes:{},sampleVisits:visits,openSample:false) }
    case "map": NavigationStack { HikingRouteDetailMap(route:routes[0],api:api,lines:routes[0].geometry!.lines,waypoints:[],isPartial:false,isInteractive:true).ignoresSafeArea() }
    case "look": NavigationStack{ TrailWardrobe(api:nil) }
    case "hike": if let session{HikingRecordingView(session:session,onClose:{}).environment(\.destinationAPI,runtime.destinationAPI)}
    default:
      PlazaExploration(api:api,place:place,routes:routes,selectRoute:nil,visits:visits,page:$page,focus:$focus,sample:true,dateControl:{
       Text(L10n.ui("未来 7 天 ⌄")).font(.headline).padding(.horizontal,20).frame(height:44).background(.regularMaterial,in:Capsule())
      },reload:{})
    }
   }.environment(runtime).tint(.outingGreen)
   .task{
    var last = ""
    let file=NSHomeDirectory()+"/Documents/shot"
    var pos=19.0
    while !Task.isCancelled {
     let v=(try? String(contentsOfFile:file,encoding:.utf8))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "trail"
     if last != v {
      last=v
      if v=="focus" || v=="solo" || v=="back" { withAnimation(.smooth(duration:0.55)){ focus=v=="focus" ? 0:v=="solo" ? 1:nil } }
      else if v=="pan" || v=="home" { for k in 0...90{let a=(1-cos(.pi*Double(k)/90))/2; page=v=="pan" ? a:1-a; try? await Task.sleep(for:.milliseconds(23))} }
      else if v=="wide" || v=="near" {
       let loc=CLLocationCoordinate2D(latitude:v=="wide" ? 36.675:36.6808,longitude:v=="wide" ? 117.021:117.0225)
       let dist: Double = v=="wide" ? 3100:850
       for sc in UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}) {
        for w in sc.windows{moveCamera(w,loc,dist)}
       }
      }
      else if v=="off" {pos=19.5}
      else{
       if v=="hike" && session==nil{
        let s=HikingRecordingSession(locationManager:manager,storeDirectory:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        s.start();_ = s.selectPublishedReference(routes[0]);session=s
       }
       current=v
      }
     }
     if let s=session,current=="hike",let pts=routes[0].geometry?.lines.first{
       let a=pts[Int(pos)],b=pts[Int(pos)+1],t=pos-floor(pos)
       let point=CLLocationCoordinate2D(latitude:a.latitude+(b.latitude-a.latitude)*t+(last=="off" ? 0.00125:0),longitude:a.longitude+(b.longitude-a.longitude)*t)
       let fix=CLLocation(coordinate:point,altitude:45,horizontalAccuracy:4,verticalAccuracy:3,course:285,speed:1.7,timestamp:Date())
       s.locationManager(manager,didUpdateLocations:[fix])
       pos=min(60,pos+0.006)
     }
     try? await Task.sleep(for:.milliseconds(180))
    }
   }
 }
}

func moveCamera(_ view:UIView,_ loc:CLLocationCoordinate2D,_ dist:Double){if let m=view as? MKMapView {m.setUserTrackingMode(.none,animated:false);m.setRegion(MKCoordinateRegion(center:HikingCoordinates.mapPoint(loc),latitudinalMeters:dist,longitudinalMeters:dist),animated:true)}else{ for child in view.subviews {moveCamera(child,loc,dist)} }}
