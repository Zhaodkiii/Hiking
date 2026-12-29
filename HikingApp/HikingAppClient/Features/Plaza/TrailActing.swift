import SceneKit

/// One eight-beat performance per hiker. All channels share the same clock,
/// even when the user changes equipment or several copies appear in a team.
@MainActor
struct TrailActing {
    typealias Point = SIMD3<Float>
    let style: Int
    let gear: Int
    let duration: Double
    let offset: Double
    let rise: Float

    init(_ look: TrailLook, slot: Int, rise: Float) {
        style = look.silhouette
        gear = look.gear
        self.rise = rise
        let seed = Int(slot.magnitude % 17)
        duration = [8.6, 8.2, 9.0, 7.1, 7.8, 6.6, 10.2][style] + Double(seed % 5)*0.067
        offset = Double((seed*7) % 17) / 17 * duration
    }

    // Seconds on the score, head pitch/yaw/roll in degrees, signed hip
    // transfer, knee compression, smile, eyebrow lift. Positive pitch looks down.
    struct Pose {
        let time: Double
        let head: Point
        let shift, bend, smile, brow: Float
        init(_ time: Double, _ pitch: Float, _ yaw: Float, _ roll: Float,
             _ shift: Float, _ bend: Float, _ smile: Float, _ brow: Float) {
            self.time = time
            head = Point(pitch,yaw,roll)
            self.shift = shift
            self.bend = bend
            self.smile = smile
            self.brow = brow
        }
    }

    static let scores: [[Pose]] = [
        // Guide on the pole: survey, plant, answer with a firm double nod.
        [.init(0, -3, 12,-3, 0.24,0.12,0.38,0),
         .init(0.84,-13,-27,4,-0.41,0.13,0.14,0.8),
         .init(1.75,-11,-24,2,-0.54,0.21,0.12,0.3),
         .init(2.51,13,-10,-2,-0.34,0.53,0.07,-0.5),
         .init(3.46,-4,27,-7,0.31,0.14,0.54,0.55),
         .init(4.35,-5,24,-6,0.46,0.17,0.81,0.4),
         .init(4.69,10,21,-3,0.32,0.49,0.7,-0.2),
         .init(5.0,-6,20,-3,0.39,0.12,0.92,0.5),
         .init(5.26,4,17,-2,0.33,0.35,0.81,0.1),
         .init(5.63,-3,16,-4,0.4,0.13,0.83,0.4),
         .init(6.83,2,-8,3,-0.18,0.26,0.49,0.14)],
        // Photographer: spot something, frame it low, check the shot, grin.
        [.init(0,-4,-14,5,-0.28,0.16,0.43,0.2),
         .init(0.59,-9,21,-9,0.37,0.08,0.35,1),
         .init(1.12,-7,19,-7,0.46,0.15,0.72,0.65),
         .init(1.48,6,11,-3,0.19,0.41,0.31,0.12),
         .init(2.13,2,0,0,-0.16,0.59,0,-0.38),
         .init(3.21,2,0,0,-0.17,0.58,0,-0.3),
         .init(3.93,22,-4,6,-0.36,0.32,0.12,0.2),
         .init(4.65,20,3,9,-0.44,0.36,0.43,0.28),
         .init(5.17,-9,-21,-9,0.31,0.08,1,0.77),
         .init(5.48,1,-19,-7,0.34,0.34,0.9,0.3),
         .init(5.75,-5,-21,-8,0.4,0.14,0.94,0.55),
         .init(6.66,-3,-16,-4,0.3,0.17,0.67,0.1)],
        // Navigator: trace two points, compare to the skyline, decide.
        [.init(0,5,13,4,0.27,0.17,0.33,0.2),
         .init(0.77,-9,27,-4,0.46,0.15,0.11,0.6),
         .init(1.26,-4,25,-6,0.41,0.22,0.06,0.23),
         .init(1.98,23,7,3,-0.28,0.38,0.04,-0.45),
         .init(2.68,22,-8,-4,-0.39,0.36,0,-0.55),
         .init(3.24,19,6,-7,-0.27,0.43,0.06,0.24),
         .init(3.85,-11,-28,8,-0.48,0.13,0.34,0.95),
         .init(4.91,-9,-26,6,-0.49,0.21,0.32,0.38),
         .init(5.52,14,-4,1,0.12,0.34,0.14,0.05),
         .init(6.14,-6,19,-4,0.43,0.06,0.8,0.7),
         .init(6.51,6,18,-3,0.34,0.41,0.75,0.17),
         .init(6.95,-4,14,-4,0.37,0.11,0.65,0.45)],
        // Wanderer: playful long hello followed by a curious head tilt.
        [.init(0,1,15,-4,0.27,0.21,0.54,0.2),
         .init(0.56,-7,-23,11,-0.29,0.11,0.71,1),
         .init(0.89,6,-18,6,-0.08,0.72,0.35,0.16),
         .init(1.44,-13,-9,-11,0.51,0.03,1,0.88),
         .init(1.83,-4,-7,-9,0.42,0.39,0.93,0.26),
         .init(2.35,-9,-12,-12,0.56,0.1,1,0.55),
         .init(3.06,-4,-8,-6,0.31,0.25,0.86,0.37),
         .init(3.76,8,11,5,-0.19,0.54,0.38,0.03),
         .init(4.39,-9,26,13,-0.54,0.09,0.73,0.89),
         .init(5.38,-6,23,10,-0.46,0.19,0.61,0.26),
         .init(6.05,5,0,-3,0.08,0.39,0.18,-0.14),
         .init(6.59,-4,-7,-6,0.29,0.13,0.77,0.69)],
        // Scout: quick target locks separated by a long, still inspection.
        [.init(0,-5,-17,-4,-0.35,0.13,0.22,0.23),
         .init(0.38,-9,19,-2,-0.14,0.12,0.1,0.58),
         .init(0.98,-8,23,3,0.34,0.09,0.1,0.23),
         .init(1.62,14,3,-6,0.22,0.32,0.1,-0.44),
         .init(2.08,21,-9,-8,0.18,0.42,0.02,-0.53),
         .init(2.78,20,6,-4,0.23,0.4,0.02,-0.22),
         .init(3.28,18,5,-4,0.21,0.34,0.2,0.08),
         .init(3.68,-9,-23,7,-0.27,0.06,0.14,0.97),
         .init(4.29,-7,-27,4,-0.47,0.17,0.19,0.39),
         .init(5.26,-6,-25,4,-0.47,0.13,0.24,0.21),
         .init(5.71,1,1,-8,-0.16,0.29,0.74,0.66),
         .init(6.48,-4,4,-5,0.16,0.16,0.6,0.21)],
        // Runner: flex, spring into a short wave, rebound, catch breath.
        [.init(0,4,13,-4,0.19,0.34,0.43,0.2),
         .init(0.36,-6,-23,6,-0.29,0.12,0.66,0.87),
         .init(0.67,8,-15,9,-0.13,0.84,0.46,0),
         .init(1.08,-12,-7,-10,0.48,0.02,1,0.96),
         .init(1.4,1,-5,-6,0.29,0.58,0.83,0.25),
         .init(1.76,-7,-8,-9,0.52,0.08,1,0.64),
         .init(2.27,0,4,-3,0.34,0.32,0.91,0.51),
         .init(2.87,9,19,7,-0.18,0.68,0.67,0.09),
         .init(3.44,-8,27,9,-0.43,0.11,0.88,0.36),
         .init(4.31,-5,22,5,-0.36,0.23,0.62,0.14),
         .init(5.07,10,-10,-4,0.11,0.62,0.23,-0.21),
         .init(5.66,-10,-17,-6,0.41,0.06,0.69,0.63),
         .init(6.53,2,-13,-5,0.37,0.36,0.61,0.18),
         .init(7.15,-4,9,2,0.11,0.16,0.52,0.37)],
        // Veteran: lean on the pole, take a slow breath and chuckle.
        [.init(0,3,-11,3,-0.29,0.32,0.32,0.17),
         .init(1.27,12,-19,5,-0.39,0.5,0.05,-0.32),
         .init(2.24,-12,12,-4,0.18,0.12,0.28,0.51),
         .init(3.21,-9,24,-5,0.31,0.16,0.38,0.42),
         .init(4.17,1,19,-9,0.28,0.29,0.73,0.45),
         .init(4.6,-11,13,-4,0.17,0.1,1,0.88),
         .init(4.91,4,11,-6,0.1,0.54,0.82,0.1),
         .init(5.22,-7,9,-5,0.11,0.21,0.96,0.56),
         .init(5.58,3,8,-2,0.1,0.44,0.78,0.13),
         .init(6.21,-4,6,1,-0.18,0.18,0.69,0.28),
         .init(7.16,3,-15,4,-0.39,0.37,0.4,0.07)]
    ]
}

private extension TrailActing {
    typealias Key = (Double, Point)
    typealias Path = [Key]

    func track<T>(_ path: Path, _ property: String, lag: Double = 0, value: (Point) -> T) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: property)
        assert(path.first?.0 == 0 && path.last!.0 < 8)
        assert(zip(path,path.dropFirst()).allSatisfy { $0.0 < $1.0 })
        animation.keyTimes = path.map { NSNumber(value:$0.0 / 8) } + [1]
        animation.values = (path + [path[0]]).map { value($0.1) }
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(controlPoints:0.36,0.04,0.54,1),count:path.count)
        animation.duration = duration
        animation.timeOffset = (offset + duration - lag).truncatingRemainder(dividingBy:duration)
        animation.repeatCount = .infinity
        return animation
    }

    static func rotation(_ degrees: Point) -> simd_quatf {
        let a = degrees * (.pi/180)
        return simd_quatf(angle:a.z,axis:[0,0,1]) * simd_quatf(angle:a.y,axis:[0,1,0]) * simd_quatf(angle:a.x,axis:[1,0,0])
    }

    func rotate(_ node: SCNNode, _ path: Path, lag: Double = 0) {
        let turns = track(path,"transform",lag:lag) { degrees in
            var m = simd_float4x4(Self.rotation(degrees))
            m.columns.3 = SIMD4(node.simdPosition,1)
            return NSValue(scnMatrix4:SCNMatrix4(m))
        }
        node.addAnimation(turns,forKey:"turn")
    }

    func move(_ node: SCNNode, _ path: Path, lag: Double = 0) {
        node.addAnimation(track(path,"position",lag:lag) { NSValue(scnVector3: SCNVector3($0)) },forKey:"reach")
    }

    // Only store vertex positions in each shared morph target. The mesh
    // library uses interleaved Float32 positions and colours, in model space.
    static var targets: [String:[SCNGeometry]] = [:]
    func morph(_ node: SCNNode, _ path: Path, count: Int,
               deform: (Int,Point) -> Point) {
        guard let geo = node.geometry, let source = geo.sources(for:.vertex).first, let name = node.name else { return }
        let key = name + String(style)
        if Self.targets[key] == nil {
            let vertices: [Point] = source.data.withUnsafeBytes { raw in
                (0..<source.vectorCount).map { i in
                    let start = source.dataOffset + i*source.dataStride
                    func axis(_ n: Int) -> Float { raw.loadUnaligned(fromByteOffset:start+n*4,as:Float.self) }
                    return Point(axis(0),axis(1),axis(2))
                }
            }
            Self.targets[key] = (0..<count).map { index in
                let shape = vertices.map { SCNVector3(deform(index,$0)) }
                return SCNGeometry(sources:[SCNGeometrySource(vertices:shape)],elements:geo.elements)
            }
        }
        let blend = SCNMorpher()
        blend.calculationMode = .normalized
        guard let shapes = Self.targets[key] else { return }
        blend.targets = shapes
        node.morpher = blend
        for i in 0..<count {
            blend.addAnimation(track(path,"weights[\(i)]") { NSNumber(value:$0[i]) },forKey:"pose\(i)")
        }
    }

    func expression(_ head: SCNNode, poses: [Pose], gaze: Path) {
        guard let eyes = head.childNode(withName:"eyes", recursively:false),
              let pupils = eyes.childNode(withName:"pupils",recursively:false),
              let brows = head.childNode(withName:"brows",recursively:false),
              let mouth = head.childNode(withName:"smile",recursively:false),
              let face = head.childNode(withName:"face",recursively:false) else { return }
        // Eyes acquire a target before the neck turns, then ease back to centre.
        let glance: Path = gaze.map { t, angle in
            (t,Point(angle.y * 0.00032, -angle.x * 0.00028,0))
        }
        move(pupils,glance,lag:-0.16)
        let blinks: [[Double]] = [[1.92,4.68,6.49],[1.39,3.54,5.46],[1.45,3.54,6.44],
                                  [0.85,3.42,5.74],[1.26,3.43,5.56],[0.65,2.58,4.88,5.17],[1.61,4.9,5.56]]
        var lids: Path = [(0,.zero)]
        for t in blinks[style] {
            if gear == 1 && (1.84...3.5).contains(t) { continue }
            lids += [(t-0.10,.zero),(t,Point(1,0,0)),(t+0.16,.zero)]
        }
        if gear == 1 { lids += [(2.02,.zero),(2.21,Point(0,1,0)),(3.22,Point(0,1,0)),(3.39,.zero)] }
        else if style == 3 || style == 5 {
            lids += [(1.48,.zero),(1.62,Point(0,1,0)),(1.81,Point(0,1,0)),(1.98,.zero)]
        }
        lids.sort { $0.0 < $1.0 }
        for node in [eyes,pupils] {
            morph(node,lids,count:2) { index,p in
                if index == 1 && p.x > 0 { return p }
                let dx = (abs(p.x)-0.106)/0.056
                let arch: Float = index == 1 ? 0.013 : -0.006
                let y = 1.551 + arch * (1-dx*dx) + (p.y-1.554)*0.085
                return Point(p.x,y,p.z - (node === pupils ? 0.055 : 0))
            }
        }
        let affect: Path = poses.map { ($0.time,Point($0.smile,$0.brow,$0.head.z)) }
        // Raise the cheeks and narrow the eyes at the peak of a smile.
        morph(face,affect,count:1) { _,p in
            let dx = (abs(p.x)-0.146)*13, dy = (p.y-1.49)*19
            let amount = p.z > 0.14 ? expf(-dx*dx-dy*dy) : 0
            return p + Point(0,0.011,0.005)*amount
        }
        eyes.addAnimation(track(affect,"scale.y") { 1 - 0.22*$0.x*$0.x + 0.07*$0.y },forKey:"squint")
        morph(brows,affect.map { ($0.0,Point(max(0,$0.1.y),max(0,-$0.1.y),0)) },count:2) { i,p in
            let side: Float = p.x < 0 ? 1 : -1
            let y: Float = i == 0 ? 0.018 + side*0.009 : -0.016 + (abs(p.x)-0.106)*0.24
            return p + Point(0,y,-y*0.29)
        }
        morph(mouth,affect.map { ($0.0,Point(1-$0.1.x,$0.1.x,0)) },count:2) { i,p in
            let height: Float = style >= 4 ? 1.436 : 1.46
            let corner = abs(p.x)*12
            let open: Float = i == 0 ? 0.34 : (style == 2 ? 1.54 : 1.13)
            let curl: Float = i == 0 ? -0.008 : 0.009
            return Point(p.x*(i == 0 ? 0.82 : 1.06),height+(p.y-height)*open+curl*corner*corner-(style == 2 ? 0.013 : 0),p.z)
        }
    }

    func wave(_ torso: SCNNode) {
        guard let arm = torso.childNode(withName:"waveShoulder",recursively:true),
              let elbow = arm.childNode(withName:"waveSleeves",recursively:true),
              let wrist = elbow.childNode(withName:"waveHands",recursively:true) else { return }
        let fast = style == 5
        let up = fast ? 1.03 : 1.44
        let down = fast ? 2.22 : 3.08
        let tucked = Point(-7,11,71)
        rotate(arm,[(0,tucked),(up-0.48,Point(-12,18,87)),(up,Point(-8,3,-9)),(up+0.26,Point(-6,2,2)),
                    (down,Point(-7,6,-4)),(down+0.66,Point(-8,12,83)),(down+1,Point(-6,9,73)),
                    (5,Point(-19,14,67)),(6.45,Point(2,6,72)),(7.14,tucked)])
        let rest = Point(28,7,72)
        let cycles = fast ? 2 : 3
        var bend: Path = [(0,rest),(up-0.4,Point(26,7,61))]
        var hand: Path = [(0,Point(-19,26,17)),(up-0.33,Point(6,40,-14))]
        for i in 0...cycles*2 {
            let t = up + (down-up)*Double(i)/Double(2*cycles)
            let sign: Float = i.isMultiple(of:2) ? 1 : -1
            let strength = 1 - Float(i)*0.056
            bend.append((t,Point(-4,5,-14 + sign*strength*18)))
            hand.append((t,Point(-6,3,sign*strength*21)))
        }
        bend += [(down+0.62,Point(32,5,70)),(down+1.1,rest),(5.2,Point(47,9,53)),(6.61,rest)]
        hand += [(down+0.72,Point(-13,32,16)),(down+1.13,Point(-19,26,17))]
        rotate(elbow,bend,lag:0.095)
        rotate(wrist,hand,lag:0.16)
        let free = SCNNode()
        TrailPerformance.pivot(free,SCNVector3(0.237,1.18,0))
        torso.childNode(withName:"greeting",recursively:false)?.addChildNode(free)
        for name in ["restHands","restSleeves"] {
            if let part = torso.childNode(withName:name,recursively:true) { free.addChildNode(part) }
        }
        rotate(free,[(0,Point(-4,0,3)),(up-0.4,Point(-21,4,4)),(up,Point(18,-5,fast ? 27 : 14)),
                     (up+0.4,Point(9,0,8)),(down,Point(5,0,14)),(down+0.65,Point(-19,5,5)),
                     (4.65,Point(6,2,9)),(6,Point(-7,0,5)),(7,Point(3,0,4))],lag:0.07)
    }
}

extension TrailActing {
    func perform(root: SCNNode, torso: SCNNode, head: SCNNode, load: SCNNode) {
        let poses = Self.scores[style]
        let neck = SCNNode()
        TrailPerformance.pivot(neck,SCNVector3(0,1.348,0.015))
        torso.addChildNode(neck)
        neck.addChildNode(head)
        head.eulerAngles = SCNVector3Zero
        var gaze: Path = poses.map { ($0.time,$0.head) }
        if gear == 1 || gear == 3 {
            gaze.removeAll { $0.0 >= 1.8 && $0.0 < 3.5 }
            let reading = gear == 3
            gaze.append(contentsOf:reading
                ? [(1.98,Point(22,7,4)),(2.64,Point(23,-8,-4)),(3.26,Point(20,6,-6))]
                : [(2.05,Point(2,0,0)),(3.27,Point(2,0,0))])
            gaze.sort { $0.0 < $1.0 }
            let height: Float = reading ? 0.137 : 0.423
            let angle: Float = reading ? -31 : -89
            let lift: Path = [(0,.zero),(1.16,.zero),(1.43,Point(0,-0.038,0.032)),
                              (2.04,Point(0,height,0.065)),(2.52,Point(0,height,0.065)),
                              (2.62,Point(0,height-0.015,0.065)),(2.81,Point(0,height,0.065)),
                              (3.3,Point(0,height,0.065)),(4.03,Point(0,-0.018,0.025)),
                              (4.32,Point(0,0.01,0.012)),(5.16,.zero)]
            move(load,lift)
            if let shoulder = torso.childNode(withName:"shoulders",recursively:false) {
                rotate(shoulder,lift.map { ($0.0,Point(angle*$0.1.y/height,0,0)) })
            }
        } else if gear == 0 { wave(torso) }
        rotate(neck,gaze)
        expression(head,poses:poses,gaze:gaze)
        let weight: Path = poses.map { ($0.time,Point(max(0,-$0.shift),max(0,$0.shift),$0.bend)) }
        let stance = SCNNode()
        stance.name = "stance"
        root.addChildNode(stance)
        let shifts: Path = poses.map { ($0.time,Point(0.126*$0.shift,-0.106*$0.bend,-0.048*$0.bend)) }
        move(stance,shifts)
        let chest: Path = poses.map { p in
            let lean = 11*p.bend - 1 + (style == 6 ? 4 : 0)
            return (p.time,Point(lean,p.head.y*0.49, -p.shift*10 + p.head.z*0.25))
        }
        rotate(torso,chest,lag:0.095)
        // A separate clavicle pivot allows breathing during the holds without
        // stretching the face, the shoes or the camera.
        let breath = SCNNode()
        TrailPerformance.pivot(breath,SCNVector3(0,0.78,0))
        stance.addChildNode(breath)
        breath.addChildNode(torso)
        rotate(breath,[(0,.zero),(1.64,Point(-1.38,0,0.26)),(3.82,Point(0.63,0,-0.28)),
                       (5.28,Point(-1.16,0,0.13)),(7.28,Point(0.38,0,-0.15))],lag:Double(style)*0.27)
        for name in ["boots","rightBoot"] {
            guard let leg = root.childNode(withName:name,recursively:false) else { continue }
            // The sole is invariant. Transfer the hip laterally, flex the knee
            // forward and pull the pelvis back down into the supporting leg.
            morph(leg,weight,count:3) { index,p in
                let u = max(0,min(1,(p.y - 0.23)/(0.51+rise)))
                let knee = 4*u*(1-u)
                if index == 2 {
                    return p + Point(p.x*0.09*knee,-0.106*u,0.136*knee-0.048*u)
                }
                let side: Float = index == 0 ? -1 : 1
                let loose: Float = side*p.x < 0 ? 0.058 : 0.011
                return p + Point(side*0.126*u,0,loose*knee)
            }
        }
        if let pole = load.childNode(withName:"pole",recursively:false) {
            // The tip stays in the ground. Solve the shaft toward the moving
            // grip, in actor space, independently of torso tilt and leg length.
            let tip = Point(-0.45,0.012,0.405)
            let grip = Point(-0.33,1.047,0.323)
            let pivot = Point(0,0.78,0)
            let shaft = grip + Point(0,rise,0) - tip
            root.addChildNode(pole)
            TrailPerformance.pivot(pole,SCNVector3(tip - Point(0,rise,0)))
            pole.simdPosition = tip
            let reach: Path = poses.indices.map { i in
                let hand = Self.rotation(chest[i].1).act(grip-pivot) + pivot + shifts[i].1
                return (poses[i].time, hand + Point(0,rise,0) - tip)
            }
            pole.addAnimation(track(reach,"transform",lag:0.05) { target in
                var m = simd_float4x4(simd_quatf(from:simd_normalize(shaft),to:simd_normalize(target)))
                m.columns.1 *= simd_length(target)/simd_length(shaft)
                m.columns.3 = SIMD4(tip,1)
                return NSValue(scnMatrix4:SCNMatrix4(m))
            },forKey:"plant")
        }
    }
}
