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
let names=en ? ["Mia","Leo","Sky","Jun","Amy","Bo","Kit","Ada","Ray","Eli","Kai","Nina","Sam","Ivy","Jo","Lin","Tom","May"]:["小满","阿远","青岚","小舟","云朵","阿泽","山风","一叶","晓峰","白露","石头","秋水","木木","晨光","小野","夏至","阿海","悠然"]
let lines=en ? ["Made it to Long Ke!","Is it sunny there?","Blue skies now!","Just reached Sai Wan","Look at that blue water","How’s the wind up top?","A nice breeze here","Made it to the beach","Anyone near the bridge?","Just crossed it!","Stopping for a photo","Can you see the islands?","Yes, crystal clear!","Taking a break at the bay","The tide is going out","I see the beach now","Just past Ham Tin","What a view!","Anyone at Sai Wan?","We’re by the stream","The clouds are lifting","See you at the beach!"]:["刚到浪茄湾！","山上出太阳了吗？","放晴啦！","到西湾了","今天海水好蓝","山顶风大吗？","微风，很舒服","终于走到沙滩啦","有人到小桥了吗？","刚过桥！","停下来拍张照","能看到小岛吗？","看得很清楚！","在海湾歇一会儿","海水在退潮","我也看到沙滩了","刚过咸田湾","这段风景真好","有人到西湾了吗？","我们在小溪边","云散开了！","沙滩见！"]
let park=en ? "Sai Kung":"西贡东郊野公园"
let indices=[9,21,33,46,57,71,84,102,119,132,143,159,177,193,206,218,229,242]
func avatars() throws ->Data{
 let f=ISO8601DateFormatter(),now=f.string(from:Date()),expires=f.string(from:Date().addingTimeInterval(100))
 let people=indices.enumerated().map{ i,k in ChatAvatar(sessionId:"p\(i)",author:ChatAuthor(id:"a\(i)",name:names[i]),areaKey:"coast",label:park,center:ChatPoint(lon:pts[k][1],lat:pts[k][0]),sampledAt:now,expiresAt:expires)}
 return try JSONEncoder().encode(ChatAvatars(items:people,revision:1,serverTime:now))
}
struct Fixture:View {
 @State var rt:ChatRuntime?
 @State var session:HikingRecordingSession?
 @State var manager=TestFix()
 @State var current="live"
 @State var conversation=ConversationSession()
 @State var pair=OutingConversation()
 @State var sharing=ChatPublicShare()
 @State var show=true
 @State var detail:HikingPublishedRoute?
 let destination=try! JSONDecoder().decode(HikingDestination.self,from:Data("""
 {"id":"park","name":"\(park)","regionCode":"HK","centerLon":114.372,"centerLat":22.397,"aliases":[],"status":"published","revision":1,"publishedRouteCount":1}
 """.utf8))
 let route:HikingPublishedRoute={
  var r=try! JSONDecoder().decode(HikingPublishedRoute.self,from:Data("""
  {"id":"r","versionId":"v","versionNo":1,"title":"\(en ? "MacLehose Trail 2":"麦理浩径第 2 段")","difficulty":"moderate","distanceM":13500,"estimatedDurationS":18000,"coverage":"complete","demo":false,"routeType":"point_to_point","ascentM":790}
  """.utf8))
  r.destinationName=park
  r.elevationProfile=[pts.indices.map{ HikingPublishedRoute.ElevationSample(distanceM:Double($0)*13500/328,altitudeM:pts[$0][2]) }]
  return r.replacingGeometry(.preview([coords]))
 }()
 func map(_ room:ChatRoom)->some View{
  let comments=LiveMapComments(enabled:show,open:{},inset:0,session:conversation,inspect:{_ in})
  let controls=LiveMapChatControls(showDanmaku:$show,composing:.constant(false),roomID:room.id,open:{})
  let bar=ChatComposer(room:room,sharing:sharing,reply:.constant(nil),mention:.constant(nil),mapControls:controls,sent:{})
  return NavigationStack{HikingChatMap(room:room,sharing:sharing,onMention:{_ in},onProfile:{_ in},more:AnyView(EmptyView()),destinationContext:destination,routes:[route],selectRoute:nil,comments:AnyView(comments),chatBar:AnyView(bar),composing:false,showingChat:false,showDanmaku:$show,routeDetail:$detail).navigationBarTitleDisplayMode(.inline)}
 }
 var body:some View{
  Group{
   if let rt,let session,let room=rt.activeRoom{
    Group{
     switch current{
     case "live":map(room)
     case "profile":
      let c=HikingRouteDetailContent(route:route,api:rt.destinationAPI)
      NavigationStack{ScrollView{VStack(alignment:.leading,spacing:0){c.overview(hasHeader:true,invite:{});c.track}}}
     case "trail":NavigationStack{HikingRouteDetailMap(route:route,api:rt.destinationAPI,lines:[coords],waypoints:[],isPartial:false,isInteractive:true).ignoresSafeArea()}
     default:HikingRecordingView(session:session,onClose:{})
     }
    }.environment(rt).environment(pair).environment(\.destinationAPI,rt.destinationAPI).environmentObject(session).tint(.outingGreen)
   }else{ProgressView()}
  }.task{await run()}
 }
 func run()async{
  let url=URL(string:"https://studio.example.invalid")!
  let api=DestinationAPI(baseURL:url,accountID:1,tokens:AuthTokenProvider(transport:URLSessionNetworkTransport(),baseURL:url,keychainService:UUID().uuidString))
  let store=try! ChatStore(directory:nil)
  let runtime=ChatRuntime(api:api,exchange:{_,path,_,_,_ in
   if path.contains("avatar-shares"){return try avatars()}
   throw ChatFailure.permission
  },store:store)
  let f=ISO8601DateFormatter()
  let room=ChatRoom(roomId:"sk",title:park,type:"destination",state:"open",revision:1,timezone:"Asia/Hong_Kong",capabilities:["read","send","image","avatar"],visibilityRevision:4,serverTime:f.string(from:Date()),destinationId:"park")
  runtime.activeRoom=room;runtime.imageOffline=true
  let s=HikingRecordingSession(locationManager:manager,storeDirectory:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
  s.start();_=s.selectPublishedReference(route)
  try! await s.liveInteraction.enter(ChatDiscovery(roomId:"sk",destinationId:"park",title:park,region:"",state:"open",match:"inside"),runtime:runtime)
  session=s;rt=runtime
  var last="",i=0,next=Date(),k=116.0
  while !Task.isCancelled{
   let v=(try? String(contentsOfFile:NSHomeDirectory()+"/Documents/shot",encoding:.utf8))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "live"
   if last != v{
    last=v
    if let dist=Double(v){
     for sc in UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}){for w in sc.windows{moveCamera(w,.init(latitude:22.396,longitude:114.371),dist)}}
    }else if v=="off"{show=false}else if v=="on"{show=true}else{current=v}
   }
   if i<5 || Date()>=next{
    let who=[0,3,9,8,4,1,5,7,13,11,14,6,16,2,15,10,12,17,0,4,6,9][i%lines.count]
    let now=f.string(from:Date())
    let row=ChatMessage(id:"m\(i)",roomId:"sk",version:1,publishSeq:String(i+1),author:ChatAuthor(id:"a\(who)",name:names[who]),mine:false,kind:"text",schemaVersion:1,body:lines[i%lines.count],submittedAt:now,publishedAt:now,expiresAt:f.string(from:Date().addingTimeInterval(3600)))
    i+=1
    try! await store.history(.init(items:[row],watermark:String(i),visibilityRevision:4,serverTime:now),in:room)
    try! await runtime.publish(room);next=Date().addingTimeInterval(1.26)
   }
   let j=Int(k),t=k-floor(k)
   let loc=CLLocationCoordinate2D(latitude:pts[j][0]*(1-t)+pts[j+1][0]*t,longitude:pts[j][1]*(1-t)+pts[j+1][1]*t)
   s.locationManager(manager,didUpdateLocations:[CLLocation(coordinate:loc,altitude:pts[j][2],horizontalAccuracy:4,verticalAccuracy:3,course:45,speed:1.5,timestamp:Date())]);k=min(155,k+0.009)
   try? await Task.sleep(for:.milliseconds(200))
  }
 }
}
func moveCamera(_ view:UIView,_ loc:CLLocationCoordinate2D,_ dist:Double){if let m=view as? MKMapView {m.setUserTrackingMode(.none,animated:false);m.setRegion(MKCoordinateRegion(center:HikingCoordinates.mapPoint(loc),latitudinalMeters:dist,longitudinalMeters:dist),animated:true)}else{ for child in view.subviews {moveCamera(child,loc,dist)} }}
