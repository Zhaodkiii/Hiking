import SceneKit
import UIKit

/// Ellie (Blender Studio / Blender Foundation, CC BY 4.0), rig adapted in BadmintonRally.
/// The route is time-compressed, so gait cadence is illustrative, independent of GPS speed.
final class HikingReplayWalker: SCNView {
    private typealias V = SIMD3<Float>
    private let model = SCNNode()
    private var bones = [String: SCNNode]()
    private var rest = [String: simd_quatf]()
    private var pelvis = V.zero
    private var ground: Float?
    private(set) var ready = false

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 60, height: 60), options: nil)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        preferredFramesPerSecond = 30
        guard let url = Bundle.main.url(forResource: "HikingEllie", withExtension: "usdz"),
              let asset = try? SCNScene(url: url) else { return }
        asset.rootNode.enumerateChildNodes { [self] node, _ in
            node.removeAllAnimations()
            if node.geometry != nil && node.name?.lowercased().contains("racket") == true {
                node.isHidden = true
            }
            for joint in node.skinner?.bones ?? [] {
                if let name = joint.name { bones[name] = joint }
            }
        }
        guard let hips = bones["pelvis"], ["thigh_R","thigh_L","shin_L","shin_R","foot_L","foot_R"].allSatisfy({ bones[$0] != nil }) else { return }
        let stage = SCNScene()
        stage.rootNode.addChildNode(model)
        // A scene owns its root. Transfer the rig and meshes together, retaining the import basis.
        let imported = SCNNode()
        imported.simdTransform = asset.rootNode.simdTransform
        model.addChildNode(imported)
        for child in asset.rootNode.childNodes { imported.addChildNode(child) }
        rest = bones.mapValues(\.simdOrientation)
        pelvis = hips.simdWorldPosition
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.08
        camera.position = SCNVector3(0, 2.85, 5)
        camera.look(at: SCNVector3(0, 0.89, 0))
        stage.rootNode.addChildNode(camera)
        pointOfView = camera
        for (kind, power, pos) in [(SCNLight.LightType.ambient, 720, V.zero), (.directional, 1150, V(-3,5,4)), (.directional, 600, V(2,2,-3))] {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = kind
            node.light?.intensity = CGFloat(power)
            node.simdPosition = pos
            if kind != .ambient { node.look(at: .init(0,0,0)) }
            stage.rootNode.addChildNode(node)
        }
        scene = stage
        ready = true
        pose(phase: 0, heading: 0, walking: false)
    }

    required init?(coder: NSCoder) { nil }

    func pose(phase: Double, heading: Double, walking: Bool, grade: Double = 0) {
        guard ready else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        model.simdOrientation = simd_quatf(angle: 0, axis: V(0,1,0))
        for (key, joint) in bones { if let base = rest[key] { joint.simdOrientation = base } }
        let a = Float(phase) * 2 * .pi
        let swing: Float = walking ? sin(a) : 0
        let incline = Float(max(-1, min(1, grade / 35)))
        let bob: Float = walking ? (0.013 + 0.006 * abs(incline)) * swing * swing : 0
        let weightShift: Float = walking ? 0.022 * cos(a) : 0
        bones["pelvis"]?.simdWorldPosition = pelvis + V(weightShift, -0.024 - bob, 0)
        func tilt(_ name: String, _ angle: Float, axis: V = V(1,0,0)) {
            guard let node = bones[name] else { return }
            node.simdWorldOrientation = simd_quatf(angle: angle, axis: axis) * node.simdWorldOrientation
        }
        tilt("spine", 0.08 + 0.15 * incline)
        tilt("pelvis", -swing * 0.055, axis: V(0,1,0))
        tilt("chest", swing * 0.13, axis: V(0,1,0))
        tilt("neck", -0.06)
        for (side, sign) in [("R",Float(1)), ("L",Float(-1))] {
            // A steadier stance phase and shorter uphill strides soften foot sliding.
            let stride = (0.8 * swing + 0.2 * swing * swing * swing) * sign * (1 - 0.32 * abs(incline))
            let lift = walking ? max(0, cos(a) * sign) : 0
            let knee = 0.20 + 0.21 * max(0, -incline)
            let flex = knee + (0.66 + 0.40 * max(0, incline)) * lift
            tilt("thigh_" + side, -0.34 * stride - flex / 2)
            tilt("shin_" + side, flex)
            tilt("foot_" + side, 0.34 * stride - flex / 2 + 0.24 * lift)
            let outward: Float = side == "R" ? -1 : 1
            aim("upper_arm_" + side, at: "forearm_" + side,
                along: V(outward * 0.13, -1, -0.17 - stride * 0.41))
            aim("forearm_" + side, at: "hand_" + side,
                along: V(outward * 0.05, -1, 0.56 - stride * 0.48))
        }
        // Keep the planted foot at the resting sole height as the other knee rises.
        if let left = bones["foot_L"], let right = bones["foot_R"], let hips = bones["pelvis"] {
            let lowest = min(left.simdWorldPosition.y, right.simdWorldPosition.y)
            if ground == nil { ground = lowest }
            let correction = max(-0.065, min(0.065, (ground ?? lowest) - lowest))
            hips.simdWorldPosition = hips.simdWorldPosition + V(0, correction, 0)
        }
        model.simdOrientation = simd_quatf(angle: .pi - Float(heading) * .pi / 180, axis: V(0,1,0))
        SCNTransaction.commit()
        setNeedsDisplay()
    }

    private func aim(_ name: String, at child: String, along direction: V) {
        guard let joint = bones[name], let tip = bones[child] else { return }
        let original = tip.simdWorldPosition - joint.simdWorldPosition
        guard simd_length_squared(original) > 0.00001 else { return }
        let rotation = simd_quatf(from: simd_normalize(original), to: simd_normalize(direction))
        joint.simdWorldOrientation = rotation * joint.simdWorldOrientation
    }
}
