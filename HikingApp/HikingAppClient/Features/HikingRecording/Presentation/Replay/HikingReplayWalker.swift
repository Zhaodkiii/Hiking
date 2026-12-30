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

    private var trailActor: SCNNode?
    private var legs: [SCNNode] = []
    private var torso: SCNNode?
    private var greeting: SCNNode?
    private var equipment: SCNNode?
    private var sleeve: SCNNode?
    private var cameraRig: SCNNode?
    private var originalShoulders: SCNNode?
    private var head: SCNNode?
    private var torsoHeight: Float = 0

    init(look: TrailLook? = nil) {
        super.init(frame: CGRect(x: 0, y: 0, width: 60, height: 60), options: nil)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        preferredFramesPerSecond = 30
        if let look {
            let stage = TrailCastStage.mapCanvas(for: look, moving: false)
            if let actor = stage.scene?.rootNode.childNode(withName: "mapHiker", recursively: false),
               let left = actor.childNode(withName: "boots", recursively: false), left.geometry != nil,
               let right = actor.childNode(withName: "rightBoot", recursively: false) {
                scene = stage.scene
                pointOfView = stage.pointOfView
                antialiasingMode = .multisampling2X
                trailActor = actor
                legs = [left, right]
                torso = actor.childNode(withName: "torso", recursively: false)
                originalShoulders = torso?.childNode(withName: "shoulders", recursively: false)
                head = torso?.childNode(withName: "portraitHead", recursively: false)
                let rig = TrailCastStage.cameraRig(for: look)
                torso?.addChildNode(rig)
                cameraRig = rig
                torsoHeight = torso?.position.y ?? 0
                greeting = torso?.childNode(withName: "greeting", recursively: false)
                equipment = torso?.childNode(withName: "loadout", recursively: false)
                sleeve = greeting?.childNode(withName: "waveSleeves", recursively: true)
                ready = true
                pose(phase: 0, heading: 0, walking: false)
                return
            }
        }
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

    func pose(phase: Double, heading: Double, walking: Bool, grade: Double = 0, celebration: Double = 0, poseTime: Double? = nil, strength: Double = 1,
              cheerTime: Double = 0, jump: Double = 0, crouch: Double = 0, bank: Double = 0, pace: Double = 0, effort: Double = 0) {
        guard ready else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        if let actor = trailActor {
            let cycle = Float(phase * 2 * .pi)
            let t = Float(poseTime ?? 0)
            let air = Float(jump)
            let bend = Float(crouch)
            let cheer = Float(cheerTime)
            func ease(_ value: Float) -> Float {
                let x = min(1, max(0, value))
                return x * x * (3 - 2 * x)
            }
            let turn = ease(Float(celebration) * 2.6)
            let aiming = ease(t / 0.48) * (1 - ease((t - 2.08) / 0.57))
            let lift = ease((t - 0.19) / 0.55) * (1 - ease((t - 1.30) / 0.65))
            let click = max(0, 1 - abs(t - Float(HikingRecapTimeline.shutter)) / 0.1)
            let walkingWeight: Float = walking ? Float(strength) : 0
            let uphill = Float(effort) * walkingWeight
            let tempo = Float(pace) * walkingWeight
            let stride = walkingWeight * (1 + 0.28 * tempo - 0.23 * uphill) * (0.86 * sin(cycle) + 0.14 * sin(3 * cycle))
            let angle = Float.pi - Float(heading) * .pi / 180
            let yaw = atan2(sin(angle), cos(angle))
            let portrait: Float = yaw < 0 ? -0.38 : 0.38
            actor.eulerAngles.y = (yaw + (portrait - yaw) * aiming) * (1 - turn)
            for (i, leg) in legs.enumerated() {
                let sign: Float = i == 0 ? 1 : -1
                let swing = max(0, sign * cos(cycle))
                leg.eulerAngles.x = sign * (0.39 * stride + 0.45 * air)
                leg.position.y = leg.pivot.m42 + (0.075 + 0.052 * uphill + 0.023 * tempo) * walkingWeight * swing * swing
            }
            torso?.position.y = torsoHeight + 0.016 * stride * stride - 0.025 * aiming - 0.13 * bend
            torso?.eulerAngles.y = (0.11 + 0.035 * tempo) * stride
            equipment?.eulerAngles.y = 0.095 * stride * (1 + 0.48 * tempo)
            originalShoulders?.eulerAngles.y = equipment?.eulerAngles.y ?? 0
            torso?.eulerAngles.x = walkingWeight * (0.04 + Float(max(-0.05, min(0.1, grade / 180))))
            torso?.eulerAngles.x += 0.18 * uphill + 0.08 * max(0, tempo)
            torso?.position.y -= uphill * (0.032 + 0.012 * cos(cycle * 2))
            head?.eulerAngles.x = 0.11 * aiming - 0.08 * lift + 0.035 * click + 0.15 * bend - 0.14 * air
            head?.eulerAngles.x += uphill * (0.09 + 0.06 * cos(cycle * 2))
            head?.eulerAngles.y = -0.07 * stride + 0.12 * aiming * (1 - lift)
            let camera = t > 0.12 && t < 2.20
            cameraRig?.isHidden = !camera
            cameraRig?.childNode(withName: "loadout", recursively: false)?.position =
                SCNVector3(0, 0.423 * lift - 0.018 * click, 0.065 * lift)
            cameraRig?.childNode(withName: "shoulders", recursively: false)?.eulerAngles.x = -1.55 * lift
            greeting?.isHidden = turn < 0.6
            equipment?.isHidden = camera || turn >= 0.6
            originalShoulders?.isHidden = camera || turn >= 0.6
            let wave = ease((cheer - 0.25) / 0.2) * (1 - ease((cheer - 1.35) / 0.30))
            sleeve?.eulerAngles.z = turn * 0.35 * sin(Float(celebration) * 15) + 0.65 * wave * sin(cheer * 16)
            torso?.eulerAngles.z = 0.11 * wave * sin(cheer * 8) + 0.03 * walkingWeight * cos(cycle)
                - 0.105 * Float(bank) * walkingWeight
            SCNTransaction.commit()
            setNeedsDisplay()
            return
        }
        model.simdOrientation = simd_quatf(angle: 0, axis: V(0,1,0))
        for (key, joint) in bones { if let base = rest[key] { joint.simdOrientation = base } }
        let a = Float(phase) * 2 * .pi
        let swing: Float = walking ? sin(a) * Float(1 + 0.26 * pace - 0.20 * effort) : 0
        let incline = Float(max(-1, min(1, grade / 35)))
        let bob: Float = walking ? (0.013 + 0.006 * abs(incline)) * swing * swing : 0
        let weightShift: Float = walking ? 0.022 * cos(a) : 0
        bones["pelvis"]?.simdWorldPosition = pelvis + V(weightShift, -0.024 - bob, 0)
        func tilt(_ name: String, _ angle: Float, axis: V = V(1,0,0)) {
            guard let node = bones[name] else { return }
            node.simdWorldOrientation = simd_quatf(angle: angle, axis: axis) * node.simdWorldOrientation
        }
        tilt("spine", 0.08 + 0.15 * incline + Float(0.13 * effort + 0.08 * max(0, pace)))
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
