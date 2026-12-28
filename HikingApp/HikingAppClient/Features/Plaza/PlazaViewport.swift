import SwiftUI

struct PlazaViewport: View {
    let visits: [PlazaVisit]
    let routes: [HikingPublishedRoute]
    @AppStorage("plaza.environment") private var vista = PlazaVista.ridge
    @Binding var page: CGFloat
    @Binding var focus: Int?
    var preview = false
    var routeHeader = false
    var lakePreview = false
    var open: () -> Void
    var activate: (PlazaVisit) -> Void
    var showRoute: (HikingPublishedRoute) -> Void
    @GestureState private var translation: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedMember: Int?

    @State private var distance: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    private var end: CGFloat { CGFloat(max(0,(visits.count-1)/2)) }
    // Keep the wrap point in the clear sector, outside even the widest camera.
    private var period: CGFloat { max(6,end+3) }
    private func constrain(_ x:CGFloat) -> CGFloat {
        let mid = end/2
        return x - period*floor((x-mid)/period+0.5)
    }
    private func zoom(_ z:CGFloat) -> CGFloat { preview ? 1 : min(1.72,max(1,z)) }
    private func anchor(_ i:Int) -> CGFloat {
        let start = i-i%2
        let left = CGFloat(visits[start].looks.count+1)
        let right = visits.indices.contains(start+1) ? CGFloat(visits[start+1].looks.count+1) : 0
        let shift = i == start ? -right : left
        return CGFloat(start/2) + 0.48*shift/(left+right)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1,geo.size.width)
            let h = max(1,geo.size.height)
            let span = zoom(distance/pinch)
            let selected = focus.flatMap { visits.indices.contains($0) ? $0 : nil }
            let position = constrain(page - (selected == nil ? translation*span/w : 0))
            let start = min(visits.count,max(0,(Int(position.rounded())-1)*2))
            let group = Array(visits.dropFirst(start).prefix(6))
            let fraction = position / period
            let heading = Int(((fraction-floor(fraction))*360).rounded()) % 360
            let turn = selected == nil || reduceMotion ? 0 : Float(max(-0.45,min(0.45,translation/250)))
            ZStack {
                PlazaScene(cast: group.map(\.looks), focus: selected.map { $0-start }, preview: preview,
                           turn:turn,travel:Float(position),span:Float(span),first:start,vista:lakePreview ? .lake : vista,turns:Float(fraction)) { index in
                    if let index { pick(index+start) }
                    else if preview { open() }
                    else { focus = nil }
                }
                if let selected {
                    let visit = visits[selected]
                    let route = routes.first(where:{ $0.versionId == visit.routeID })
                    VStack(spacing: 10) {
                        Spacer().frame(height:max(geo.safeAreaInsets.top,49)+17)
                        Button { if let route { showRoute(route) } } label: {
                            RouteCloud(visit:visit,route:route)
                        }
                        .buttonStyle(.plain).disabled(route == nil)
                        .accessibilityIdentifier("plaza.trail")
                        .frame(maxWidth: min(340,w*0.85))
                        Spacer()
                        if let selectedMember, visit.looks.indices.contains(selectedMember) {
                            Text(visit.team?.member == true && selectedMember == 0 ? L10n.ui("我 · ") + visit.looks[0].specialty : visit.specialties?[selectedMember] ?? L10n.ui("示意形象 · 成员信息以队伍详情为准"))
                                .font(.caption.bold()).padding(9).background(.regularMaterial,in:Capsule())
                        }
                        Button { activate(visit) } label: {
                            Text(visit.action).font(.headline).padding(.horizontal,32).frame(minHeight:50)
                                .background(Color.outingGreen,in:Capsule()).foregroundStyle(.white)
                                .overlay(Capsule().stroke(.white.opacity(0.9),lineWidth:2))
                        }.accessibilityIdentifier("plaza.action")
                        .padding(.bottom,max(geo.safeAreaInsets.bottom,32)+10)
                    }.frame(width:w,height:h)
                    .transition(.opacity.combined(with:.scale(scale:0.94)))
                    if visit.team != nil {
                        let n = visit.looks.count
                        let size = max(4.48,(CGFloat(n)*1.01+0.30)*h/w)
                        ForEach(0..<n,id:\.self) { j in
                            Button {
                                selectedMember = selectedMember == j ? nil : j
                            } label: {
                                Text(visit.team?.member == true && j == 0 ? L10n.ui("我") : visit.specialties?[j] ?? (j == 0 ? L10n.ui("组队") : L10n.ui("同行"))).font(.caption.bold())
                                    .padding(.horizontal,8).padding(.vertical,5).background(.regularMaterial,in:Capsule())
                            }
                            .position(x:w/2+(CGFloat(j)-CGFloat(n-1)/2)*0.928*h/size,y:h*(0.62-1.28/size))
                        }
                    }
                } else {
                    ForEach(Array(group.enumerated()),id:\.element.id) { local,item in
                        let i = local+start
                        Button { pick(i) } label: {
                            PlazaBubble(item:item,preview:preview,showInvite:!routeHeader)
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("plaza.select.\(i)")
                        .frame(maxWidth:w*0.46)
                        .scaleEffect(1/span)
                        .position(x:w*(0.5+(anchor(i)-position)/span),
                                  y:routeHeader ? max(136,h*0.403) : h*(preview ? (i%2 == 0 ? 0.317 : 0.333) : (0.631-(i%2 == 0 ? 0.154 : 0.124)/span)))
                        .accessibilityHidden(abs(anchor(i)-position) > span*0.53)
                    }
                    if !preview {
                        VStack { Spacer()
                            Button {
                                page = 0
                                distance = 1
                            } label: {
                                HStack(spacing:7) {
                                    Image(systemName:"location.north.fill").rotationEffect(.degrees(-Double(heading)))
                                    Text(L10n.ui(vista.rawValue))
                                    Text("\(heading)°").monospacedDigit()
                                    Image(systemName:"arrow.counterclockwise").font(.caption)
                                }.font(.subheadline.weight(.semibold))
                                    .padding(.horizontal,15).frame(height:42)
                                    .foregroundStyle(.white).background(.black.opacity(0.43),in:Capsule())
                            }.accessibilityIdentifier("plaza.position").accessibilityHint(L10n.ui("回到起点"))
                            .padding(.bottom,48)
                        }
                    }
                }
            }
            .foregroundStyle(.primary).tint(.primary)
            .clipped()
            .contentShape(Rectangle())
            .plazaGestures(preview:preview,translation:$translation,pinch:$pinch,
                           dragged:{ dx in
                if let selected {
                    let next = selected + (dx<0 ? 1 : -1)
                    if abs(dx)>65,visits.indices.contains(next) {
                        page = CGFloat(next/2)
                        focus = next
                    }
                } else { page = constrain(page-dx*span/w) }
            }, magnified:{ value in
                if selected == nil { distance = zoom(distance/value) }
            })
            .animation(reduceMotion ? nil : .easeInOut(duration:0.57),value:selected)
                .onChange(of:focus) { selectedMember = nil }
        }
    }
    private func pick(_ i:Int) {
        if preview { focus = i;open() }
        else if focus == nil { focus = i }
    }

}

private struct RouteCloud: View {
    let visit: PlazaVisit
    let route: HikingPublishedRoute?
    var body: some View {
        VStack(spacing:4) {
            if let route {
                PlazaTrail(route:route)
            }
            Text(visit.label).font(.title3.bold()).lineLimit(1)
            if let person = visit.person {
                Text(visit.specialties?.first ?? L10n.ui("徒步")).font(.callout.bold()).foregroundStyle(.green)
                if !person.note.isEmpty { Text(person.note).font(.footnote).lineLimit(2) }
            }
            Text(visit.time).font(.subheadline.weight(.semibold))
            if let area = visit.team?.area, !area.isEmpty { Text(area).font(.footnote).lineLimit(1) }
            if let route {
                Text("\(route.title) · \(route.distanceM/1000,specifier:"%.1f") km ›").font(.footnote.bold()).lineLimit(1)
            } else { Text(visit.trail ?? L10n.ui("未指定线路")).font(.footnote) }
        }
        .multilineTextAlignment(.center).minimumScaleFactor(0.76)
        .padding(.horizontal,20).padding(.vertical,11)
        .background {
            ZStack {
                Capsule().fill(.white)
                Ellipse().fill(.white).scaleEffect(x:0.75,y:1.1).offset(x:-15)
                Ellipse().fill(.white).scaleEffect(x:0.55,y:1.14).offset(x:30)
                Circle().fill(.white).frame(width:14).offset(y:22).frame(maxHeight:.infinity,alignment:.bottom)
            }.compositingGroup().shadow(color:.black.opacity(0.15),radius:10,y:6)
        }.foregroundStyle(Color(red:0.09,green:0.20,blue:0.16))
    }
}


private struct PlazaBubble: View {
    let item: PlazaVisit
    let preview: Bool
    let showInvite: Bool
    var body: some View {
        VStack(spacing:2) {
            Text(item.label).font(.subheadline.bold()).lineLimit(1)
            Text(preview ? shortTime : item.time).font(.caption).lineLimit(1)
            if preview && showInvite && item.person?.invites == true && item.person?.mine != true {
                Text(L10n.ui("邀同行")).font(.caption.bold())
                    .padding(.horizontal,13).padding(.vertical,2)
                    .foregroundStyle(Color(red:0.03,green:0.34,blue:0.14))
                    .background(Color.green.opacity(0.18),in:Capsule())
            }
        }.minimumScaleFactor(0.76)
            .padding(.horizontal,11).padding(.vertical,6)
            .foregroundStyle(.black)
            .background {
                RoundedRectangle(cornerRadius:14).fill(.white.opacity(0.97))
                    .overlay(alignment:.bottom) {
                        RoundedRectangle(cornerRadius:2).fill(.white).frame(width:10,height:10)
                            .rotationEffect(.degrees(45)).offset(y:4)
                    }
                    .shadow(color:.black.opacity(0.17),radius:4,y:2)
            }
    }
    private var shortTime: String {
        let weekday = OutingClock.label.string(from:item.date).split(separator:" ").last ?? ""
        let clock = item.team?.departure ?? item.person?.departure ?? L10n.ui("待定")
        return "\(weekday) \(clock.prefix(5))"
    }
}


// Only horizontal pans belong to the small window. Reject vertical motion
// before recognition so the parent UIScrollView can start on the scene.
private struct PlazaHorizontalPan: UIGestureRecognizerRepresentable {
    let delta: (CGFloat)->Void
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in:pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }
    func makeCoordinator(converter:CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context:Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }
    func handleUIGestureRecognizerAction(_ recognizer:UIPanGestureRecognizer,context:Context) {
        guard recognizer.state == .began || recognizer.state == .changed || recognizer.state == .ended else { return }
        delta(recognizer.translation(in:recognizer.view).x)
        recognizer.setTranslation(.zero,in:recognizer.view)
    }
}

private extension View {
    @ViewBuilder func plazaGestures(preview:Bool,translation:GestureState<CGFloat>,pinch:GestureState<CGFloat>,
                                    dragged:@escaping (CGFloat)->Void,magnified:@escaping (CGFloat)->Void) -> some View {
        if preview {
            gesture(PlazaHorizontalPan(delta:dragged))
        } else {
            simultaneousGesture(DragGesture(minimumDistance:9)
                .updating(translation) { v,state,_ in
                    if abs(v.translation.width) > abs(v.translation.height) { state = v.translation.width }
                }.onEnded { v in
                    if abs(v.translation.width) > abs(v.translation.height) { dragged(v.translation.width) }
                })
            .simultaneousGesture(MagnifyGesture().updating(pinch) { value,state,_ in
                state = value.magnification
            }.onEnded { value in magnified(value.magnification) })
        }
    }
}
