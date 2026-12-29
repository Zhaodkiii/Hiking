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
let pts=try! JSONDecoder().decode([[Double]].self,from:Data(contentsOf:Bundle.main.url(forResource:"path",withExtension:"json")!))
let coords=pts.map{ CLLocationCoordinate2D(latitude:$0[0],longitude:$0[1]) }
let group=en ? "Sunrise Crew":"追光小队"
let park=en ? "Wugong Mountain":"武功山"
let names=en ? ["Mia","Leo","Sam"]:["小满","阿远","林溪"]
struct Fixture:View {
 @State var runtime:ChatRuntime?
 @State var session:HikingRecordingSession?
 @State var manager=TestFix()
 @State var current=""
 @State var routes=[HikingPublishedRoute]()
 @State var pair=OutingConversation()
 @State var selected:String?="v0"
 @State var messages=[ChatMessage]()
 var body:some View {
  Group{
   if let runtime,let session,let room=runtime.activeRoom{
    Group{
     switch current {
     case "chat","party": NavigationStack { ChatTimelineView(room:room,firstUnread:nil,focus:nil,session:ConversationSession(),visible:true,jump:0,canMarkRead:false,inspect:{_ in},reply:{_ in},report:{_ in},context:{_ in}){ ChatComposer(room:room,sharing:ChatPublicShare(),reply:.constant(nil),mention:.constant(nil)){} }.id(room.id).navigationTitle(room.title).navigationBarTitleDisplayMode(.inline) }
     case "cards": VStack { ForEach(routes.prefix(4)){ r in HikingLiveRouteCards(routes:[r],selectedID:.constant(r.versionId),onOpen:{_ in}) } }.background(.gray.opacity(0.1))
     case "profile":
      let c=HikingRouteDetailContent(route:routes[0],api:runtime.destinationAPI)
      NavigationStack{ ScrollView{ VStack(alignment:.leading,spacing:0){ c.overview(hasHeader:true,invite:{});c.track } } }
     case "rows": VStack(alignment:.leading,spacing:12){ForEach(messages){ m in LiveCommentRow(message:m,inspect:{_ in},show:{}) } }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.mint.opacity(0.25))
     default:HikingRecordingView(session:session,onClose:{})
     }
    }.environment(runtime).environment(pair).environment(\.destinationAPI,runtime.destinationAPI).environmentObject(session).tint(.outingGreen)
   } else {ProgressView()}
  }.task {
   let url=URL(string:"https://studio.example.invalid")!
   let api=DestinationAPI(baseURL:url,accountID:1,tokens:AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:url,keychainService:UUID().uuidString))
   let titles=en ? ["Golden Summit","Cloud Meadow","Shigu Temple","Sunrise Ridge"]:["金顶往返线","云中草甸线","石鼓寺登山线","日出山脊线"]
   for i in 0...3 {
    let len=[11600,8300,5400,7200][i]
    var r=try! JSONDecoder().decode(HikingPublishedRoute.self,from:Data("""
    {"id":"\(i)","versionId":"v\(i)","versionNo":1,"title":"\(titles[i])","difficulty":"moderate","distanceM":\(len),"estimatedDurationS":\(len*2),"coverage":"complete","demo":false,"routeType":"loop","ascentM":\([1340,960,520,860][i])}
    """.utf8))
    r.destinationName=park
    r.elevationProfile=[stride(from:0,to:1203,by:8).map{ HikingPublishedRoute.ElevationSample(distanceM:Double($0)*Double(len)/1202,altitudeM:pts[$0][2]) }]
    routes.append(r.replacingGeometry(.preview([Array(coords.prefix(1203-i*210))])))
   }
   var last=""
   while !Task.isCancelled {
    let v=(try? String(contentsOfFile:NSHomeDirectory()+"/Documents/shot",encoding:.utf8))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
    if last != v {
     last=v
     if v=="zoom" || v=="wide"{
      for sc in UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}) {for w in sc.windows{moveCamera(w,coords[399],v=="zoom" ? 1600:3300)}}
     }else{
      let team=v=="team" || v=="party"
      let store=try! ChatStore(directory:nil)
      let rt=ChatRuntime(api:api,exchange:{_,_,_,_,_ in throw ChatFailure.permission},store:store)
      let stamp=ISO8601DateFormatter()
      let now=stamp.string(from:Date()),exp=stamp.string(from:Date().addingTimeInterval(3600))
      let room=ChatRoom(roomId:v,title:team ? group:park,type:v=="party" ? "team":"destination",state:"open",revision:1,timezone:"Asia/Shanghai",capabilities:["read","send","image"],visibilityRevision:4,serverTime:now,destinationId:"park")
      rt.activeRoom=room
      let lines=team ? (en ? ["Made it to the ridge!","Still on the steps.","Meet at the pavilion?","Sure, I'll wait here.","I see you!"]:["我到山脊了！","我还在石阶这边","在亭子碰头？","好，我在这等你们","看到你们啦！"]):(en ? ["Just past Shigu Temple","Is the summit still foggy?","It's clearing up!","Can you see the clouds?","A whole sea of clouds!"]:["刚过石鼓寺","金顶的雾散了吗？","刚散，出太阳了！","能看到云海吗？","满山都是云海！"])
      let rows=lines.enumerated().map{ i,b in ChatMessage(id:"m\(i)",roomId:v,version:1,publishSeq:String(i+1),author:ChatAuthor(id:"\(i%3)",name:names[i%3]),mine:i==(team ? 2:1),kind:"text",schemaVersion:1,body:b,submittedAt:now,publishedAt:now,expiresAt:exp)}
      try! await store.history(.init(items:rows,watermark:"5",visibilityRevision:4,serverTime:now),in:room)
      try! await rt.publish(room)
      let s=HikingRecordingSession(locationManager:manager,storeDirectory:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
      s.start();_=s.selectPublishedReference(routes[0])
      if v=="hike" || v=="team"{
       try? await s.liveInteraction.enter(ChatDiscovery(roomId:v,destinationId:"park",title:room.title,region:"",state:"open",match:"inside"),runtime:rt)
       if team {
        let info=try! JSONDecoder().decode(PlanLiveSnapshot.self,from:Data("""
        {"planId":"p","roomId":"team","title":"\(group)","role":"leader","mapEnabled":true,"mapVisible":true,"lifecycle":"active","expiresAt":"\(exp)","myId":"me","memberRevision":1,"itineraryRevision":1,"routeRevision":1,"recruiting":false,"maxPeople":6,"adoptedCount":3,"adoptedByMe":true,"members":[{"id":"0","name":"\(names[0])","role":"member"},{"id":"1","name":"\(names[1])","role":"member"},{"id":"me","name":"Me","role":"leader"}],"requests":[]}
        """.utf8))
        let t=s.liveInteraction.team
        t.bind(rt);t.enter(info);t.setVisible(true);s.liveInteraction.teamChannel=true
        let points=[444,353].enumerated().map{i,k in ChatTeamPoint(sessionId:"s\(i)",author:.init(id:"\(i)",name:names[i]),point:.init(lon:pts[k][1],lat:pts[k][0]),sampledAt:now,expiresAt:stamp.string(from:Date().addingTimeInterval(60)),accuracyM:6)}
        t.receivePositions(.init(items:points,memberRevision:1,serverTime:now))
       }
      }
      messages=rows;session=s;runtime=rt;current=v
     }
    }
    if let s=session {s.locationManager(manager,didUpdateLocations:[CLLocation(coordinate:coords[399],altitude:1388,horizontalAccuracy:4,verticalAccuracy:3,course:130,speed:1.4,timestamp:Date())])}
    try? await Task.sleep(for:.milliseconds(280))
   }
  }
 }
}
func moveCamera(_ view:UIView,_ loc:CLLocationCoordinate2D,_ dist:Double){if let m=view as? MKMapView {m.setUserTrackingMode(.none,animated:false);m.setRegion(MKCoordinateRegion(center:HikingCoordinates.mapPoint(loc),latitudinalMeters:dist,longitudinalMeters:dist),animated:true)}else{ for child in view.subviews {moveCamera(child,loc,dist)} }}
