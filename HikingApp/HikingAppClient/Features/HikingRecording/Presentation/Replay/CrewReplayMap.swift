import SceneKit
import MapKit
import SwiftUI

/// One map and clock. Paths live below the marker layer and the reusable actor views.
final class CrewCanvas: MKMapView {
    final class Player {
        let track: CrewTrack
        let color: UIColor
        let ink: ReplayRouteInk
        let tag = UIButton(type: .custom)
        var actor: HikingReplayWalker?
        var phase = 0.0, facing = 0.0, pace = 0.0, effort = 0.0
        var state: CrewTrack.State
        var offset = 0.0
        var point: MKMapPoint
        init(_ track: CrewTrack, index: Int) {
            self.track = track
            color = [.systemOrange, .systemBlue, .systemPink, .systemTeal, .systemPurple, .systemIndigo][index % 6]
            ink = ReplayRouteInk(path: track.path)
            ink.teamColor(color)
            state = track.state(at: track.start)
            point = MKMapPoint(track.path.frame(at: 0).coordinate)
            tag.backgroundColor = color
            tag.layer.cornerRadius = 11
            tag.layer.borderColor = UIColor.white.cgColor
            tag.layer.borderWidth = 1.5
            tag.titleLabel?.font = .systemFont(ofSize: 11, weight: .bold)
            tag.accessibilityLabel = track.name
        }
    }
    private var players = [Player]()
    private var timeline: CrewTimeline?
    private var staged = [UUID:HikingReplayWalker]()
    func prime(_ mine: CrewTrack) {
        frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let extent = ReplayRouteInk(path: mine.path).extent
        if !extent.isNull { setVisibleMapRect(fitted(extent), animated: false) }
        layoutIfNeeded()
    }
    func stage(_ track: CrewTrack) {
        let actor = HikingReplayWalker(look: track.look)
        actor.frame = CGRect(x: 0, y: 0, width: 70, height: 70)
        if let scene = actor.scene { actor.prepare([scene], completionHandler: nil) }
        staged[track.id] = actor
    }
    private let marks = UIView()
    private var flags = [(CrewMarker, UILabel)]()
    private var target: MKMapRect?
    private var previous = 0.0
    private var full = MKMapRect.null
    private var lastSize = CGSize.zero
    var select: ((UUID) -> Void)?

    init(_ timeline: CrewTimeline?) {
        super.init(frame: .zero)
        isRotateEnabled = false
        isScrollEnabled = false
        isZoomEnabled = false
        isPitchEnabled = false
        overrideUserInterfaceStyle = .light
        let config = MKStandardMapConfiguration(elevationStyle: .flat)
        config.pointOfInterestFilter = .excludingAll
        preferredConfiguration = config
        if let timeline { install(timeline) }
    }

    func install(_ timeline: CrewTimeline) {
        self.timeline = timeline
        players = timeline.tracks.enumerated().map { Player($1, index: $0) }
        let ids = Set(timeline.tracks.map(\.id))
        staged = staged.filter { ids.contains($0.key) }
        full = players.first?.ink.extent ?? .null
        for player in players {
            addSubview(player.ink)
        }
        marks.isUserInteractionEnabled = false
        addSubview(marks)
        for player in players {
            addSubview(player.tag)
            let id = player.track.id
            player.tag.addAction(UIAction { [weak self] _ in self?.select?(id) }, for: .touchUpInside)
            for marker in player.track.markers {
                let label = UILabel()
                label.backgroundColor = .white
                label.textAlignment = .center
                label.font = .systemFont(ofSize: 13, weight: .bold)
                label.layer.cornerRadius = 12
                label.clipsToBounds = true
                label.textColor = player.color
                label.accessibilityLabel = player.track.name + " · " + marker.title
                flags.append((marker,label))
                marks.addSubview(label)
            }
        }
    }
    required init?(coder: NSCoder) { nil }

    private func fitted(_ box: MKMapRect) -> MKMapRect {
        let minWidth = MKMapPointsPerMeterAtLatitude(box.origin.coordinate.latitude) * 240
        let w = max(minWidth, box.width / 0.68, box.height / 0.51 * bounds.width / bounds.height)
        let h = w * bounds.height / bounds.width
        return MKMapRect(x: box.midX - w/2, y: box.midY - h*0.53, width: w, height: h)
    }

    func render(_ elapsed: Double, focus: UUID?) {
        guard let timeline, bounds.width > 0, bounds.height > 0, !full.isNull else { return }
        let dt = min(0.08, max(0, elapsed - previous))
        previous = elapsed
        let frame = timeline.frame(elapsed)
        let ending = elapsed >= timeline.arrival
        let focus = ending ? players.first?.track.id : (focus ?? players.first?.track.id)
        var box = MKMapRect.null
        for p in players {
            p.state = p.track.state(at: frame.time)
            let current = p.track.path.frame(at: p.state.progress)
            p.point = MKMapPoint(current.coordinate)
            p.ink.advance(current)
            p.ink.alpha = focus == p.track.id ? 1 : 0.32
            p.tag.isHidden = true
            p.actor?.isHidden = true
            if p.state.visible && focus == p.track.id {
                box = box.union(MKMapRect(origin: p.point, size: .init(width: 1, height: 1)))
                let next = p.track.state(at: frame.time + min(30, timeline.span * 0.012))
                if next.visible {
                    let ahead = MKMapPoint(p.track.path.frame(at: next.progress).coordinate)
                    box = box.union(MKMapRect(origin: ahead, size: .init(width: 1, height: 1)))
                }
            }
        }
        // Keep the last framing through a GPS gap instead of jumping out to the overview.
        let goal: MKMapRect
        if ending || elapsed < 0.42 { goal = fitted(full) }
        else if box.isNull { goal = target ?? fitted(full) }
        else { goal = fitted(box) }
        let last = target ?? goal
        let k = lastSize != bounds.size ? 1 : 1 - exp(-dt / (ending ? 0.34 : 0.20))
        let width = last.width + (goal.width - last.width) * k
        let height = width * bounds.height / bounds.width
        let rect = MKMapRect(x: last.midX + (goal.midX - last.midX) * k - width/2,
                             y: last.midY + (goal.midY - last.midY) * k - height/2, width: width, height: height)
        target = rect
        lastSize = bounds.size
        setVisibleMapRect(rect, animated: false)
        for p in players { p.ink.project(in: self) }
        marks.frame = bounds
        var groups: [Int: (UILabel, Int, Bool)] = [:]
        for (m,label) in flags {
            label.isHidden = true
            guard m.time <= frame.time || ending else { continue }
            let location = HikingCoordinates.mapPoint(.init(latitude: m.lat, longitude: m.lon))
            let pt = convert(location, toPointTo: self)
            guard bounds.contains(pt) else { continue }
            let key = Int(pt.x/36) + 10000 * Int(pt.y/36)
            var group = groups[key] ?? (label, 0, false)
            group.1 += max(1, m.photos.count)
            group.2 = group.2 || !m.photos.isEmpty
            groups[key] = group
            let face = group.0
            face.isHidden = false
            face.text = (group.2 ? "▣" : "⚑") + (group.1 > 1 ? " \(group.1)" : "")
            face.frame = CGRect(x: pt.x - 16, y: pt.y - 14, width: 36, height: 24)
        }
        let visible = players.filter { $0.state.visible }
        func priority(_ player: Player) -> Int {
            if player.track.id == focus { return 0 }
            return player.track.id == frame.event?.owner ? 1 : 2
        }
        let order = visible.sorted { priority($0) < priority($1) }
        var places = [CGPoint]()
        var reserved = [CGFloat]()
        var tags = [UIButton]()
        var counts = [Int:Int]()
        for (index,p) in order.enumerated() {
            let anchor = convert(p.point.coordinate, toPointTo: self)
            guard bounds.insetBy(dx: -20, dy: -30).contains(anchor) else { continue }
            let current = p.track.path.frame(at: p.state.progress)
            let rate = bounds.width / visibleMapRect.width * MKMapPointsPerMeterAtLatitude(current.coordinate.latitude)
            let motion = ReplayWalkerMotion(path: p.track.path, frame: current, progress: p.state.progress,
                                            pointsPerMeter: rate, closeUp: 0, fallback: p.facing)
            var foot = CGPoint(x: anchor.x + motion.offset.dx, y: anchor.y + motion.offset.dy)
            if visible.count > 6, let group = places.firstIndex(where: { hypot($0.x-foot.x,$0.y-foot.y) < 46 }) {
                counts[group, default: 1] += 1
                tags[group].setTitle("×\(counts[group] ?? 2)", for: .normal)
                continue
            }
            // Reserve the target, not the animated position, to avoid switching lanes each frame.
            for shift in [0.0, -50, 50, -100, 100, 150, -150] {
                let x = anchor.x + motion.offset.dx + shift
                if x > 20, x < bounds.width - 20,
                   !places.indices.contains(where: { abs(reserved[$0] - x) < 45 && abs(places[$0].y - foot.y) < 62 }) {
                    foot.x = x
                    break
                }
            }
            reserved.append(foot.x)
            let natural = anchor.x + motion.offset.dx
            p.offset += (foot.x - natural - p.offset) * (1 - exp(-dt / 0.12))
            foot.x = natural + p.offset
            places.append(foot)
            tags.append(p.tag)
            p.tag.isHidden = false
            let limit = visible.count > 3 ? 3 : 5
            p.tag.setTitle(" \(p.track.name.prefix(limit)) ", for: .normal)
            p.tag.sizeToFit()
            let hero = index < 6
            p.tag.bounds.size = CGSize(width: max(40,p.tag.bounds.width+6), height: 23)
            p.tag.center = CGPoint(x: foot.x, y: foot.y - (hero ? 67 : 12))
            if tags.dropLast().contains(where: { !$0.isHidden && $0.frame.intersects(p.tag.frame) }) {
                p.tag.center.y -= 25
            }
            p.tag.layer.zPosition = p.track.id == focus ? 2 : 1
            guard hero else { continue }
            if p.actor == nil {
                if let donor = players.first(where: { other in other.actor != nil && other.actor?.isHidden == true && !order.prefix(6).contains(where: { candidate in candidate === other }) }) {
                    donor.actor?.removeFromSuperview()
                    donor.actor = nil
                }
                let actor = staged.removeValue(forKey: p.track.id) ?? HikingReplayWalker(look: p.track.look)
                insertSubview(actor, belowSubview: p.tag)
                actor.layer.shadowOpacity = 0.24
                actor.layer.shadowRadius = 2
                actor.layer.shadowPath = UIBezierPath(ovalIn: CGRect(x: 23, y: 61, width: 24, height: 5)).cgPath
                p.actor = actor
            }
            let taking = frame.event?.owner == p.track.id && frame.event?.hold != 0
            let walking = p.state.speed > 0.04 && (frame.event?.hold ?? 0) == 0 && !ending
            let smooth = 1 - exp(-dt / 0.17)
            let delta = (motion.heading - p.facing) * Double.pi / 180
            p.facing += atan2(sin(delta), cos(delta)) * 180 / .pi * smooth
            p.pace += (min(1, max(-1, (p.state.speed - 1.1) * 1.25)) - p.pace) * smooth
            let grade = p.track.path.grade(at: p.state.progress) ?? 0
            p.effort += (min(1, max(0, grade / 20)) - p.effort) * smooth
            if walking { p.phase += dt * (1.55 + p.pace * 0.48 - p.effort * 0.27) }
            p.actor?.isHidden = false
            p.actor?.frame = CGRect(x: foot.x-35, y: foot.y-63, width: 70, height: 70)
            p.actor?.pose(phase: p.phase, heading: p.facing, walking: walking, grade: grade,
                          celebration: ending && p.track.finished ? min(1,elapsed-timeline.arrival) : 0,
                          poseTime: taking ? frame.age : nil, cheerTime: max(0,elapsed-timeline.arrival-1),
                          pace: p.pace, effort: p.effort)
        }
    }
}

struct CrewReplayMap: UIViewRepresentable {
    let timeline: CrewTimeline
    let sync: CrewReplaySync
    let elapsed: Double
    let focus: UUID?
    let select: (UUID) -> Void
    func makeUIView(context: Context) -> CrewCanvas { sync.takeMap(timeline) }
    func updateUIView(_ view: CrewCanvas, context: Context) {
        view.select = select
        view.render(elapsed, focus: focus)
    }
}
