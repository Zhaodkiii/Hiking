const fs=require("fs");let s=fs.readFileSync("Studio.swift","utf8")
s="import MapKit\n"+s.replace('Array(["带队","摄影","识路","跟拍"].prefix(team.size))','Array((en ? ["Guide","Photo","Scout","Video"]:["带队","摄影","识路","跟拍"]).prefix(team.size))').replace('var pos=15.0','var pos=19.0').replace('pos=21','pos=19.5').replace('else if v=="off"',`else if v=="wide" || v=="near" {
       let loc=CLLocationCoordinate2D(latitude:v=="wide" ? 36.675:36.6808,longitude:v=="wide" ? 117.021:117.0225)
       let dist: Double = v=="wide" ? 3100:850
       for sc in UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}) {
        for w in sc.windows{moveCamera(w,loc,dist)}
       }
      }
      else if v=="off"`).replace('last=="off" ? 0.00125','last=="off" ? 0.00125')
s+='\nfunc moveCamera(_ view:UIView,_ loc:CLLocationCoordinate2D,_ dist:Double){if let m=view as? MKMapView {m.setUserTrackingMode(.none,animated:false);m.setRegion(MKCoordinateRegion(center:HikingCoordinates.mapPoint(loc),latitudinalMeters:dist,longitudinalMeters:dist),animated:true)}else{ for child in view.subviews {moveCamera(child,loc,dist)} }}\n'
fs.writeFileSync('Studio.swift',s)
