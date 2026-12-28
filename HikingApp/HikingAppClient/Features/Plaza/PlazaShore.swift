import SwiftUI

/// Matte paintings behind the 3D stage. Only the water highlights vary with time.
struct PlazaShore: View {
    let close: Bool
    var pan: CGFloat = 0
    var wide = false
    var span: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase
    private static let plates = ["PlazaLake","PlazaPortrait","PlazaPanorama"].compactMap { name in
        Bundle.main.path(forResource:name,ofType:"png").flatMap(UIImage.init(contentsOfFile:))
    }
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let panorama = wide
            let lens = close || !panorama || w > h ? 1 : 1 + (1.72-span)*0.135
            ZStack {
                if Self.plates.count == 3 {
                Image(uiImage:Self.plates[close ? 1 : panorama ? 2 : 0])
                    .resizable().scaledToFill()
                    .frame(width:w*lens,height:h*lens)
                    .offset(x:close ? 0 : pan * max(0,(h*lens*2.49-w)*0.49))
                    .id(close).transition(.opacity)
                }
                TimelineView(.animation(minimumInterval:1/18,paused:reduce || phase != .active)) { tick in
                    Canvas { ctx,size in
                        let time = tick.date.timeIntervalSinceReferenceDate
                        for i in 0..<48 {
                            let reflection = (0.54-0.5)*h*lens*2.49+pan*max(0,(h*lens*2.49-w)*0.49)
                            let x = 0.5+(close ? 0.15 : reflection/w)+sin(Double(i*799))*0.08
                            let y = (close ? 0.457 : panorama ? 0.38 : 0.346)+cos(Double(i*11))*0.047
                            let pulse = pow(max(0,sin(time*2.8+Double(i*431))),5)
                            let r = 0.85+pulse*(close ? 3.8 : 1.8)
                            ctx.opacity = pulse*0.8
                            ctx.fill(Path(ellipseIn:CGRect(x:x*size.width,y:y*size.height,width:r*2.6,height:r*1.24)),with:.color(.white))
                        }
                    }
                }
            }.frame(width:w,height:h).clipped()
        }.allowsHitTesting(false)
    }
}
