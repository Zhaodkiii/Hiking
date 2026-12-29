import SceneKit

/// Pivots use the Y-up coordinate system shared by both mobile mesh libraries.
@MainActor
enum TrailPerformance {
    typealias V = SCNVector3
    typealias Beat = (Double, Float, Float, Float)

    static func pivot(_ node: SCNNode, _ p: V) {
        node.pivot = SCNMatrix4MakeTranslation(p.x, p.y, p.z)
        node.position = p
    }

    /// Beats are absolute times. Repeated poses intentionally hold the gaze.
    static func play(_ node: SCNNode, _ beats: [Beat], rate: Double = 1, translate: Bool = false) {
        var last = 0.0
        var actions: [SCNAction] = []
        for (t,x,y,z) in beats {
            let duration = (t-last)*rate
            last = t
            let action: SCNAction = translate
                ? .move(to: V(x,y,z), duration: duration)
                : .rotateTo(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), duration: duration, usesShortestUnitArc: true)
            action.timingMode = .easeInEaseOut
            actions.append(action)
        }
        node.runAction(.repeatForever(.sequence(actions)), forKey: translate ? "shift" : "gesture")
    }

    static func settle(_ leg: SCNNode, hip: V, rate: Double, delay: Double = 0) {
        pivot(leg, hip)
        func delayed(_ beats: [Beat]) -> [Beat] {
            guard delay > 0 else { return beats }
            let start = beats.last!
            return [(delay,start.1,start.2,start.3)] + beats.map { ($0.0+delay,$0.1,$0.2,$0.3) }
        }
        play(leg, delayed([(0.32,-0.26,0,-0.05),(0.57,-0.12,0,-0.065),(4.6,-0.12,0,-0.065),
                   (4.84,0.08,0,0.02),(5.12,0,0,0),(8.4,0,0,0)]), rate: rate)
        play(leg, delayed([(0.27,hip.x,hip.y+0.065,hip.z),(0.57,hip.x,hip.y+0.008,hip.z),
                   (4.6,hip.x,hip.y+0.008,hip.z),(4.86,hip.x,hip.y+0.05,hip.z),
                   (5.12,hip.x,hip.y,hip.z),(8.4,hip.x,hip.y,hip.z)]),rate:rate,translate:true)
    }

    static func glance(_ eyes: SCNNode, amount: Float, rate: Double) {
        play(eyes, [(0.14,0,0,0),(0.24,amount,0.003,0),(1.2,amount,0.003,0),
                    (1.31,0,0,0),(3.82,0,0,0),(3.94,-amount,-0.002,0),
                    (5.24,-amount,-0.002,0),(5.38,0,0,0),(7,0,0,0)], rate: rate, translate: true)
    }

    #if DEBUG
    static func expedition(id: Int, chest: SCNNode, head: SCNNode, grouped: Bool) {
        let rate = grouped ? 1.09 : 1.0
        switch id {
        case 0: // Carl braces on the cane, takes stock and gives a reluctant nod.
            play(head, [(0.35,0.08,-0.1,0.04),(1.14,-0.11,0.42,-0.06),(2.1,-0.08,0.4,-0.07),
                        (2.7,0.02,-0.08,0),(3.03,0.18,-0.12,0.02),(3.4,-0.04,-0.12,0.02),
                        (4.8,-0.02,-0.12,0),(5.47,0.11,-0.49,0.065),(6.6,0.08,-0.45,0.065),(7.4,0,0,0)])
            play(chest, [(1.36,-0.06,0.09,-0.025),(2.2,-0.06,0.09,-0.025),(3.1,0.045,0,0.01),
                         (4.3,0,0,0),(5.9,0.038,-0.085,0.04),(7.4,0,0,0)])
        case 1: // Russell catches someone's eye, plants his boot and calls out.
            play(head, [(0.51,-0.09,0.34,0.04),(1.06,-0.13,0.32,0.06),(1.63,0.02,-0.22,-0.14),
                        (2.32,-0.17,-0.12,-0.04),(3,-0.05,0.05,-0.15),(3.6,-0.11,0.08,-0.04),
                        (4.46,0.12,-0.32,-0.12),(5.4,0.11,-0.39,-0.1),(6.38,-0.035,0,-0.09),(7,0,0,0)],rate:rate)
            play(chest, [(0.68,-0.03,0.21,0.09),(1.3,0.08,0.08,0.07),(1.92,-0.08,-0.12,-0.09),
                         (2.6,0.02,-0.08,-0.035),(3.35,-0.045,0,-0.075),(4.92,0.05,-0.16,0.07),(7,0,0,0)],rate:rate)
        case 2: // Dug sniffs twice, cocks his head and checks the other side.
            play(head, [(0.43,0.29,0.16,0.03),(0.6,0.18,0.16,0.03),(0.79,0.31,0.16,0.03),
                        (1.2,-0.21,0.38,-0.38),(2,-0.16,0.4,-0.34),(2.33,-0.09,-0.35,0.22),
                        (2.94,-0.12,-0.31,0.13),(3.69,0.01,0.07,-0.06),(4.7,0,0,0)])
        default: // Kevin inspects the ground, then snaps upright to scan the canopy.
            play(chest, [(0.7,0.23,-0.13,-0.04),(0.98,0.16,-0.19,0),(1.3,0.22,-0.22,0.04),
                         (1.7,-0.105,0.09,0),(2.68,-0.06,0.19,-0.025),(4.4,0,0,0)])
            play(head, [(0.31,0.25,-0.34,0.08),(0.88,0.31,-0.39,0.09),(1.46,0.14,-0.18,0),
                        (1.75,-0.2,0.36,-0.11),(2.7,-0.16,0.32,-0.13),(3.08,0.09,-0.49,0.23),
                        (3.83,0,-0.49,0.17),(4.4,0,0,0)])
        }
    }
    #endif

    static func greet(arm: SCNNode, forearm: SCNNode, palm: SCNNode, rate: Double) {
        // The shoulder carries the weight. The wrist completes the wave a beat later.
        play(arm, [(0.32,0,0.14,-0.15),(1.23,0,0.08,-0.08),(1.57,0,0.08,0.04),
                   (2.36,0,0.11,1.37),(2.63,0,0.14,1.31),(4.76,0,0.1,1.32),
                   (5.39,0,0.17,-0.08),(5.96,0,0,0)], rate:rate)
        play(forearm, [(0.26,0.19,0,-0.55),(0.58,0.14,0,0.06),(0.91,0.17,0,-0.49),
                       (1.26,0.18,0,0.01),(1.58,0.15,0,-0.23),(2.51,-0.34,0,1.12),
                       (2.81,-0.48,0,1.04),(4.85,-0.38,0,1.09),(5.53,0.18,0,-0.34),
                       (5.96,0,0,0)],rate:rate)
        play(palm, [(0.37,0,0,-0.18),(0.68,0,0,0.18),(1.02,0,0,-0.17),
                    (1.4,0,0,0.11),(1.79,0,0,-0.16),(2.72,0,0.87,0.22),
                    (4.91,0,0.84,0.23),(5.69,0,0,-0.1),(5.96,0,0,0)],rate:rate)
    }

    static func hike(_ look: TrailLook, head: SCNNode, chest: SCNNode, gear: SCNNode, rate: Double) {
        switch look.gear {
        case 0: // Lead the greeting with the eyes, lean into the wave and recover.
            play(head, [(0.39,-0.12,-0.39,-0.14),(0.72,0.065,-0.34,-0.08),(1.04,-0.12,-0.28,-0.16),
                        (1.66,0.02,0.08,0.05),(2.42,-0.23,0.4,0.11),(3.12,-0.14,0.48,0.06),
                        (4.47,0.13,0.02,-0.09),(4.84,-0.05,0.03,0.04),(5.96,0,0,0)],rate:rate)
            play(chest, [(0.53,-0.055,-0.19,0.115),(1.38,-0.04,-0.14,0.055),
                         (2.28,0.04,0.13,-0.08),(4.04,-0.06,0.15,-0.02),(5.96,0,0,0)],rate:rate)
        case 2: // Check the trail, shift onto the pole, look back to the group.
            play(head, [(0.85,-0.17,-0.51,0.04),(1.67,-0.16,-0.46,0.01),(2.2,0.16,-0.26,0.025),
                        (2.84,0.07,0.1,-0.04),(3.33,-0.05,0.51,-0.07),(4.24,-0.02,0.48,-0.06),
                        (4.52,0.14,0.39,0),(4.88,-0.07,0.41,0),(6.2,0,0,0)],rate:rate)
            play(chest, [(1.05,-0.03,-0.09,0.046),(2.41,0.063,-0.034,0.037),
                         (3.56,0.026,0.087,-0.046),(4.94,-0.035,0.075,0),(6.2,0,0,0)],rate:rate)
        default:
            let down: Float = look.gear == 3 ? 0.44 : 0.045
            play(head, [(0.63,-0.105,0.4,0.08),(1.22,-0.08,0.38,0.065),
                        (1.95,down,-0.03,-0.065),(2.75,down,-0.08,-0.09),(3.45,down,0.055,-0.05),
                        (4.28,-0.07,-0.36,0.08),(5.12,0,-0.39,0.055),
                        (5.82,0.1,0,0),(6.09,-0.055,0,0),(7,0,0,0)],rate:rate)
            play(chest, [(0.91,-0.04,0.155,0.048),(1.42,0.02,0.12,0.04),
                         (2.3,0.035,0,-0.034),(3.35,0.015,0,-0.022),(4.66,-0.04,-0.155,0.065),
                         (5.23,-0.03,-0.155,0.05),(6.2,0.015,0,0),(7,0,0,0)],rate:rate)
        }
        if look.gear == 1 || look.gear == 3 {
            let camera = look.gear == 1
            let lift: Float = camera ? 0.43 : 0.135
            play(gear, [(1.15,0,0,0),(1.43,0,-0.045,0.024),(2.08,0,lift,0.05),
                        (2.54,0,lift,0.05),(2.65,0,lift-0.013,0.05),(2.85,0,lift,0.05),
                        (3.35,0,lift,0.05),(4.19,0,0,0),(7,0,0,0)],rate:rate,translate:true)
        } else if look.gear == 2 {
            pivot(gear,V(-0.4,0.02,0.34))
            play(gear, [(1.12,0.06,0,0.04),(2.86,0.02,0,-0.02),(4.33,-0.045,0,-0.038),(7,0,0,0)],rate:rate)
        }
    }
}
