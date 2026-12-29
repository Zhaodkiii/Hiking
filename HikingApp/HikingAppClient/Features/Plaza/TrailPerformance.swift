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

    #if DEBUG
    /// Beats are absolute times. Repeated poses intentionally hold the gaze.
    static func play(_ node: SCNNode, _ beats: [Beat], translate: Bool = false) {
        var last = 0.0
        var actions: [SCNAction] = []
        for (t,x,y,z) in beats {
            let duration = t-last
            last = t
            let action: SCNAction = translate
                ? .move(to: V(x,y,z), duration: duration)
                : .rotateTo(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), duration: duration, usesShortestUnitArc: true)
            action.timingMode = .easeInEaseOut
            actions.append(action)
        }
        node.runAction(.repeatForever(.sequence(actions)), forKey: translate ? "shift" : "gesture")
    }

    static func period(_ id: Int) -> Double { [7.4,7.0,4.7,4.4][id] }

    static func glance(_ eyes: SCNNode, id: Int) {
        let targets: [[Beat]] = [
            [(0.29,-0.006,0,0),(0.53,0.012,0.003,0),(2.1,0.009,0,0),(2.31,-0.004,0,0),
             (4.78,-0.004,0,0),(4.94,-0.012,-0.004,0),(6.6,-0.009,0,0),(7.4,0,0,0)],
            [(0.2,0.009,0.003,0),(1,0.006,0,0),(1.16,-0.009,0.002,0),(2.38,-0.004,0,0),
             (2.56,0.005,0,0),(3.75,0.003,0,0),(3.92,-0.008,-0.004,0),(5.4,-0.005,0,0),(7,0,0,0)],
            [(0.32,0.005,-0.009,0),(0.8,0.004,-0.009,0),(0.97,0.011,0.006,0),(1.96,0.009,0.003,0),
             (2.1,-0.013,0.004,0),(2.9,-0.01,0,0),(3.17,0.005,0,0),(4.7,0,0,0)],
            [(0.14,0,-0.011,0),(1.25,0,-0.009,0),(1.42,0,0.009,0),(2.66,0,0.006,0),
             (2.82,0,-0.007,0),(3.85,0,-0.004,0),(4.4,0,0,0)]
        ]
        play(eyes,targets[id],translate:true)
    }

    static func expedition(id: Int, chest: SCNNode, head: SCNNode) {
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
                        (4.46,0.12,-0.32,-0.12),(5.4,0.11,-0.39,-0.1),(6.38,-0.035,0,-0.09),(7,0,0,0)])
            play(chest, [(0.68,-0.03,0.21,0.09),(1.3,0.08,0.08,0.07),(1.92,-0.08,-0.12,-0.09),
                         (2.6,0.02,-0.08,-0.035),(3.35,-0.045,0,-0.075),(4.92,0.05,-0.16,0.07),(7,0,0,0)])
        case 2: // Dug sniffs twice, cocks his head and checks the other side.
            play(chest, [(0.48,0.067,0,0.02),(0.85,0.081,0,0.018),(1.27,-0.081,0.092,-0.088),
                         (2.05,-0.045,0.073,-0.04),(2.54,-0.019,-0.093,0.073),(3.76,0.031,0,0.015),(4.7,0,0,0)])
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
}
