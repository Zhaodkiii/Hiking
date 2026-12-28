import SwiftUI
import MapKit

/// Decorative terrain is deliberately schematic. Each track, including any breaks, follows the route geometry.
struct PlazaTrail: View {
    let route: HikingPublishedRoute
    private var tracks: [[MKMapPoint]] {
        (route.geometry?.lines ?? []).filter { $0.count > 1 }.map { line in
            let strideBy = max(1,line.count/260)
            return stride(from:0,to:line.count-1,by:strideBy).map { MKMapPoint(line[$0]) } + [MKMapPoint(line[line.count-1])]
        }
    }
    var body: some View {
        let lines = tracks
        if !lines.isEmpty {
            Canvas { context,size in
                let w = size.width, h = size.height
                let rect = lines.joined().reduce(MKMapRect.null) {
                    $0.union(.init(x:$1.x,y:$1.y,width:1,height:1))
                }
                let scale = min(w*0.74/rect.width,h*0.58/(rect.height*0.56))
                func project(_ p: MKMapPoint) -> CGPoint {
                    CGPoint(x:w*0.5+(p.x-rect.midX)*scale,y:h*0.53+(p.y-rect.midY)*scale*0.56)
                }
                func hill(_ i:Int, _ n:Int, _ drop:CGFloat) -> CGPoint {
                    let a = Double(i)/Double(n)*2*Double.pi
                    let s = 1 + 0.036*sin(7*a) + 0.026*sin(13*a)
                    return CGPoint(x:w*(0.5+0.472*cos(a)*s),y:h*(0.51+0.406*sin(a)*s)+drop)
                }
                for dy in [5,3,0] {
                    var meadow = Path()
                    for i in 0...120 {
                        let p = hill(i,120,CGFloat(dy))
                        if i == 0 { meadow.move(to:p) } else { meadow.addLine(to:p) }
                    }
                    let colors:[Color] = dy == 0 ? [Color(red:0.47,green:0.76,blue:0.32),Color(red:0.9,green:0.94,blue:0.48)]
                        : [Color(red:0.42,green:0.58,blue:0.24),Color(red:0.72,green:0.56,blue:0.36)]
                    context.fill(meadow,with:.linearGradient(Gradient(colors:colors),startPoint:.zero,endPoint:CGPoint(x:w,y:h)))
                }
                if let first = lines.first?.first, let last = lines.last?.last {
                    let loop = lines.count == 1 && first.distance(to:last)<max(35,route.distanceM*0.025)
                    for segment in lines {
                        let path = Path { p in p.addLines(segment.map(project)) }
                        if loop {
                            context.fill(path,with:.linearGradient(Gradient(colors:[.cyan,.mint.opacity(0.64)]),
                                startPoint:CGPoint(x:w/2,y:h),endPoint:.zero))
                        }
                        for (color,thick) in [(Color.white,6.8),(Color(red:0.01,green:0.38,blue:0.14),3.9)] {
                            context.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:thick,lineCap:.round,lineJoin:.round))
                        }
                    }
                    for i in [0,2,4,7,11,12,16,19,21,22,25,27] {
                        let p = hill(i,30,0)
                        let r = CGFloat(4+i%4)
                        context.fill(Path(ellipseIn:CGRect(x:p.x-r,y:p.y-2,width:r*1.8,height:4)),with:.color(.black.opacity(0.16)))
                        context.fill(Path(CGRect(x:p.x-1,y:p.y-r,width:2,height:r)),with:.color(.brown))
                        context.fill(Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r*2.4,width:r*2,height:r*2)),
                                     with:.linearGradient(Gradient(colors:[i%3 == 0 ? .pink : .yellow,.green,Color.outingGreen]),
                                         startPoint:CGPoint(x:p.x+r,y:p.y-2.3*r),endPoint:CGPoint(x:p.x-r,y:p.y-0.5*r)))
                    }
                    let start = project(first)
                    context.fill(Path(ellipseIn:CGRect(x:start.x-5,y:start.y-3,width:10,height:6)),with:.color(.white))
                    context.fill(Path(CGRect(x:start.x-1,y:start.y-19,width:2,height:19)),with:.color(.white))
                    let flag = Path { p in
                        p.addLines([CGPoint(x:start.x,y:start.y-21),CGPoint(x:start.x+13,y:start.y-16),CGPoint(x:start.x,y:start.y-11)])
                        p.closeSubpath()
                    }
                    context.fill(flag,with:.color(.orange))
                }
            }.frame(width:205,height:91)
                .shadow(color:.black.opacity(0.18),radius:3,y:5)
                .accessibilityHidden(true)
        }
    }
}
