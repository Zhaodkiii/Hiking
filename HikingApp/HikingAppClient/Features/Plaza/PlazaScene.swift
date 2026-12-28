import SceneKit
import SwiftUI

nonisolated struct TrailLook: Codable, Hashable {
    var hair = 0
    var hat = 0
    var coat = 0
    var gear = 0
    var skill = 0
    #if DEBUG
    static let characters = ["Carl", "Russell", "Dug", "Kevin"]
    static let characterNames = ["卡尔", "小罗", "道格", "凯文"]
    var character: String?
    var characterIndex: Int? { character.flatMap { Self.characters.firstIndex(of: $0) } }
    #endif

    static let skills = ["徒步", "摄影", "认路", "带队", "观鸟", "露营"]
    static let presets = [
        TrailLook(hair: 0, hat: 0, coat: 0, gear: 2, skill: 3),
        TrailLook(hair: 1, hat: 2, coat: 2, gear: 1, skill: 1),
        TrailLook(hair: 2, hat: 1, coat: 3, gear: 3, skill: 2),
        TrailLook(hair: 2, hat: 1, coat: 1, gear: 1, skill: 1)
    ]
    static let palette = [0xFF831A, 0x268DE1, 0xF9D7A0, 0x729542, 0xB39AF0, 0xF9706E]
    var specialty: String { L10n.ui(Self.skills.indices.contains(skill) ? Self.skills[skill] : "徒步") }
    var tint: UIColor {
        let value = Self.palette.indices.contains(coat) ? Self.palette[coat] : Self.palette[0]
        return UIColor(red: CGFloat(value >> 16)/255, green: CGFloat(value >> 8 & 255)/255,
                       blue: CGFloat(value & 255)/255, alpha: 1)
    }
}

// Geometry is shared across previews, not the scene, camera or animation state.
@MainActor
private enum PlazaAssets {
    static let meshes = load(Bundle.main.url(forResource:"TrailPlaza", withExtension:"meshdata"))
    #if DEBUG
    static let studyMeshes = load(Bundle.main.url(forResource: "UpCast", withExtension: "meshdata"))
    #endif
    private static func load(_ url: URL?) -> [String: SCNGeometry] {
        struct Part: Decodable { let vertices, triangles, normals: Data }
        guard let url,
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              let parts = try? PropertyListDecoder().decode([String: Part].self, from: bytes) else { return [:] }
        return parts.mapValues { part in
            let count = part.vertices.count / 28
            let xyz = SCNGeometrySource(data: part.vertices, semantic: .vertex, vectorCount: count,
                usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 28)
            let rgba = SCNGeometrySource(data: part.vertices, semantic: .color, vectorCount: count,
                usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 12, dataStride: 28)
            let normals = SCNGeometrySource(data:part.normals,semantic:.normal,vectorCount:count,
                usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,dataOffset:0,dataStride:12)
            let triangles = SCNGeometryElement(data: part.triangles, primitiveType: .triangles,
                primitiveCount: part.triangles.count/12, bytesPerIndex: 4)
            let geometry = SCNGeometry(sources: [xyz, normals, rgba], elements: [triangles])
            let mat = SCNMaterial()
            mat.lightingModel = .blinn
            mat.specular.contents = UIColor(white:0.25,alpha:1)
            mat.shininess = 0.22
            mat.isDoubleSided = true
            geometry.materials = [mat]
            return geometry
        }
    }

    static func node(_ name: String, tint: UIColor? = nil) -> SCNNode {
        #if DEBUG
        let node = SCNNode(geometry: name.contains(".") ? studyMeshes[name] : meshes[name])
        #else
        let node = SCNNode(geometry: meshes[name])
        #endif
        if let copy = node.geometry?.copy() as? SCNGeometry,
           let mat = copy.firstMaterial?.copy() as? SCNMaterial {
            if let tint { mat.diffuse.contents = tint }
            if ["camera","eyes"].contains(name) {
                mat.specular.contents = UIColor(white:0.76,alpha:1)
                mat.shininess = 0.71
            } else if name == "face" || name.hasSuffix("Hands") {
                mat.specular.contents = UIColor(white:0.205,alpha:1)
                mat.shininess = 0.125
            } else if name.hasPrefix("hair") {
                mat.specular.contents = UIColor(red:0.51,green:0.34,blue:0.27,alpha:1)
                mat.shininess = 0.31
            }
            copy.materials = [mat]
            node.geometry = copy
        }
        return node
    }

    #if DEBUG
    private static func expressions(on mesh: SCNNode, key: String, moving: Bool, id: Int) {
        let names = ["Smile","Wonder","Blink","WaveIn","WaveOut","Curl","Grip","Swing","Wag","Ruffle"]
        let shapes = names.compactMap { label -> (String,SCNGeometry)? in
            guard let shape = studyMeshes["@"+key+"."+label] else { return nil }
            return (label,shape)
        }
        guard !shapes.isEmpty else { return }
        let morpher = SCNMorpher()
        morpher.calculationMode = .normalized
        morpher.targets = shapes.map { $0.1 }
        mesh.morpher = morpher
        for (i,item) in shapes.enumerated() {
            if !moving {
                morpher.setWeight(item.0 == "Smile" ? 0.52 : 0,forTargetAt:i)
                continue
            }
            let track = CAKeyframeAnimation(keyPath:"weights[\(i)]")
            track.duration = 6.8+Double(id)*0.33
            track.timeOffset = Double(id)*0.41
            track.repeatCount = .infinity
            switch item.0 {
            case "Smile":
                track.keyTimes = [0,0.11,0.29,0.37,0.47,0.63,0.73,0.84,1]
                track.values = [0.42,0.12,0,0.41,0.96,0.81,0.27,0.12,0.42]
            case "Wonder":
                track.keyTimes = [0,0.1,0.2,0.29,0.38,1]
                track.values = [0,0,0.91,0.53,0,0]
            case "WaveIn":
                track.keyTimes = [0,0.24,0.33,0.406,0.477,0.547,0.616,0.7,1]
                track.values = [0,0,0.94,0,0.82,0,0.58,0,0]
            case "WaveOut":
                track.keyTimes = [0,0.145,0.242,0.326,0.405,0.478,0.548,0.618,0.71,0.83,1]
                track.values = [0,0,0.53,0,0.9,0,0.81,0,0.34,0,0]
            case "Curl":
                track.keyTimes = [0,0.18,0.292,0.35,0.398,0.452,0.53,0.61,0.695,0.815,1]
                track.values = [0.57,0.76,0,0.16,0,0.16,0,0.19,0,0.85,0.57]
            case "Grip":
                track.keyTimes = [0,0.11,0.232,0.351,0.507,0.618,0.719,0.85,1]
                track.values = [0.22,0.05,0.98,0.78,0.08,0.27,0.18,0.86,0.22]
            case "Swing":
                track.keyTimes = [0,0.182,0.326,0.48,0.7,0.896,1]
                track.values = [0.12,0.62,0.2,0.97,0,0.33,0.12]
            case "Wag":
                track.keyTimes = [0,0.11,0.22,0.29,0.36,0.43,0.5,0.57,0.64,0.71,0.8,0.91,1]
                track.values = [0.22,0.05,0.97,0,1,0,0.97,0,0.86,0.08,0.75,0,0.22]
            case "Ruffle":
                track.keyTimes = [0,0.17,0.258,0.326,0.395,0.52,0.7,0.8,0.92,1]
                track.values = [0,0,0.9,0.03,0.62,0,0,0.57,0,0]
            default:
                track.keyTimes = [0,0.082,0.094,0.114,0.734,0.744,0.767,1]
                track.values = [0,0,1,0,0,1,0,0]
            }
            if let times = track.keyTimes {
                track.timingFunctions = Array(repeating: CAMediaTimingFunction(name:.easeInEaseOut),count:times.count-1)
            }
            morpher.addAnimation(track,forKey:item.0)
        }
    }

    // External comparison assets stay in the simulator's data container.
    static func studyActor(slot: Int, moving: Bool, grouped: Bool) -> SCNNode? {
        let id = slot % 4
        let name = TrailLook.characters[id]
        guard studyMeshes[name+".head"] != nil else { return nil }
        let root = SCNNode()
        let body = SCNNode()
        let head = SCNNode()
        root.addChildNode(body)
        body.addChildNode(head)
        let neck = [SCNVector3(0.062,1.19,0.20),SCNVector3(-0.04,1.026,0.08),
                    SCNVector3(0,0.68,0.088),SCNVector3(0,2.031,0.19)][id]
        head.pivot = SCNMatrix4MakeTranslation(neck.x,neck.y,neck.z)
        head.position = neck
        let size: Float = grouped ? [0.84,0.80,0.795,0.708][id] : [0.92,0.91,0.9,0.78][id]
        if grouped { body.position.x = [-0.09,-0.108,0.048,0.035][id] }
        body.scale = SCNVector3(size,size,size)
        body.eulerAngles.y = grouped ? [-0.18,0.065,-0.08,0.875][id] : [0.20,-0.102,-0.39,1.075][id]
        let upper = ["head","hair","nose","glasses","eye","iris","lids","brows","cap","mouth","beak","ears"]
        for key in studyMeshes.keys where key.hasPrefix(name+".") {
            let part = String(key.dropFirst(name.count+1))
            let mesh = node(key)
            let target = upper.contains(part) ? head : body
            expressions(on: mesh,key:key,moving:moving,id:id)
            if part == "iris", moving {
                let shift = SCNAction.moveBy(x:id == 1 ? 0.007 : -0.006,y:0.002,z:0,duration:0.12)
                shift.timingMode = .easeInEaseOut
                mesh.runAction(.repeatForever(.sequence([.wait(duration:0.67+0.39*Double(id)),shift,
                    .wait(duration:1.18),shift.reversed(),.wait(duration:2.2)])))
            }
            if ["suit","pack","cap"].contains(part) {
                mesh.geometry?.firstMaterial?.specular.contents = UIColor(white:0.08,alpha:1)
                mesh.geometry?.firstMaterial?.shaderModifiers = [.surface: """
                    #pragma body
                    float3 p = _surface.position;
                    float weave = sin(890.0*p.x+524.0*p.z)*sin(940.0*p.y-136.0*p.z);
                    _surface.diffuse.rgb *= 1.0 + 0.056*weave;
                    """]
            }
            target.addChildNode(mesh)
        }
        if moving {
            let turn: CGFloat = [0.108,-0.152,0.244,-0.168][id]
            let glance = SCNAction.rotateBy(x:id == 0 ? 0.039 : -0.054,y:turn,z:id == 2 ? -0.155 : 0.047,duration:0.67)
            glance.timingMode = .easeInEaseOut
            head.runAction(.repeatForever(.sequence([.wait(duration:0.83+0.39*Double(id)),glance,
                .wait(duration:0.57),glance.reversed(),.wait(duration:1.55)])))
            let breath = CABasicAnimation(keyPath:"scale.y")
            breath.fromValue = size
            breath.toValue = size * (id == 2 ? 1.018 : 1.006)
            breath.duration = 1.4 - Double(id)*0.13
            breath.autoreverses = true
            breath.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            breath.repeatCount = .infinity
            body.addAnimation(breath,forKey:"breath")
        }
        return root
    }
    #endif

    static func hiker(_ look: TrailLook, moving: Bool, slot:Int, grouped:Bool) -> SCNNode {
        let root = SCNNode()
        let shadow = SCNNode()
        shadow.name = "shadow"
        let sprite = SCNNode(geometry:shadowPlane)
        sprite.eulerAngles.x = -.pi/2
        sprite.position = SCNVector3(0,0.009,0.76)
        sprite.renderingOrder = 1
        shadow.addChildNode(sprite)
        root.addChildNode(shadow)
        #if DEBUG
        if let id = look.characterIndex ?? (PlazaDemo.castStudy ? slot : nil), let actor = studyActor(slot:id,moving:moving,grouped:grouped) {
            root.addChildNode(actor)
            if id % 4 == 2 { sprite.scale = SCNVector3(0.8,0.52,1); sprite.position.z = 0.36 }
            return root
        }
        #endif
        let boots = node("boots")
        boots.name = "boots"
        root.addChildNode(boots)
        let torso = SCNNode()
        torso.name = "torso"
        root.addChildNode(torso)
        let pose = [1:"hold", 2:"grip", 3:"hold"][look.gear] ?? "bare"
        torso.addChildNode(node("coat",tint:look.tint))
        torso.addChildNode(node("body"))
        let gear = SCNNode()
        gear.name = "loadout"
        torso.addChildNode(gear)
        gear.addChildNode(node(pose+"Sleeves",tint:look.tint))
        gear.addChildNode(node(pose+"Hands"))
        let greeting = SCNNode()
        greeting.name = "greeting"
        torso.addChildNode(greeting)
        let arm = SCNNode()
        arm.position = SCNVector3(-0.43,1.248,0)
        arm.pivot = SCNMatrix4MakeTranslation(-0.43,1.248,0)
        arm.addChildNode(node("waveSleeves",tint:look.tint))
        arm.addChildNode(node("waveHands"))
        greeting.addChildNode(arm)
        greeting.addChildNode(node("restSleeves",tint:look.tint))
        greeting.addChildNode(node("restHands"))
        if moving {
            let wave = SCNAction.rotateBy(x:0,y:0,z:-0.5,duration:0.43)
            wave.timingMode = .easeInEaseOut
            let cycle = SCNAction.sequence([wave,wave.reversed()])
            arm.runAction(.repeatForever(.sequence([cycle,cycle,.wait(duration:2.6)])))
        }
        if let prop = [1:"camera", 2:"pole", 3:"map"][look.gear] {
            gear.addChildNode(node(prop))
        }
        let head = SCNNode()
        head.name = "portraitHead"
        head.pivot = SCNMatrix4MakeTranslation(0,1.548,0)
        head.position.y = 1.548
        head.eulerAngles.y = 0.082
        head.eulerAngles.z = look.hair == 2 ? 0.066 : -0.03
        torso.addChildNode(head)
        let eyes = node("eyes")
        eyes.pivot = SCNMatrix4MakeTranslation(0,1.552,0)
        eyes.position.y = 1.552
        head.addChildNode(eyes)
        for name in ["face","smile","brows","hair\(look.hair)"] { head.addChildNode(node(name)) }
        if look.hat == 1 {
            head.addChildNode(node("cap", tint: look.tint))
            head.addChildNode(node("capBadge"))
        } else if look.hat == 2 { head.addChildNode(node("hat")) }
        if moving {
            let delay = Double((slot*7+look.gear*3)%13)*0.11
            let breathe = SCNAction.moveBy(x:0,y:0.012,z:0,duration:1.16+delay*0.22)
            breathe.timingMode = .easeInEaseOut
            torso.runAction(.repeatForever(.sequence([breathe,breathe.reversed()])))
            let glance = SCNAction.rotateBy(x:-0.048,y:look.hair == 0 ? 0.22 : -0.2,z:0.065,duration:0.79)
            glance.timingMode = .easeInEaseOut
            head.runAction(.repeatForever(.sequence([.wait(duration:0.45+delay),
                glance,.wait(duration:0.45),glance.reversed(),.wait(duration:1.54)])))
            let blink = CAKeyframeAnimation(keyPath:"scale.y")
            blink.values = [1,1,0.07,1,1]
            blink.keyTimes = [0,0.76,0.782,0.804,1]
            blink.duration = 3.25+delay
            blink.timeOffset = delay
            blink.repeatCount = .infinity
            eyes.addAnimation(blink,forKey:"blink")
        }
        return root
    }

    // A lightweight penumbra on the plaza floor. Local +Z points away from
    // the sun. The head softens more than the shoes nearest the ground.
    static let shadowPlane: SCNPlane = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let mask = UIGraphicsImageRenderer(size:CGSize(width:140,height:240),format:format).image { ctx in
            let c = ctx.cgContext
            for i in 0..<11 {
                let softness = CGFloat(i)
                let silhouette = CGMutablePath()
                silhouette.addEllipse(in:CGRect(x:37,y:143,width:66,height:63).insetBy(dx:-softness,dy:-softness))
                silhouette.addEllipse(in:CGRect(x:28,y:78,width:84,height:99).insetBy(dx:-softness*0.6,dy:-softness*0.6))
                for x in [38,74] {
                    silhouette.addRoundedRect(in:CGRect(x:CGFloat(x),y:31,width:28,height:85).insetBy(dx:-softness*0.28,dy:-softness*0.25),cornerWidth:14,cornerHeight:14)
                }
                c.setFillColor(UIColor(red:0.12,green:0.07,blue:0.16,alpha:0.038).cgColor)
                c.addPath(silhouette)
                c.fillPath()
            }
        }
        let plane = SCNPlane(width:1.4,height:2.1)
        plane.firstMaterial?.lightingModel = .constant
        plane.firstMaterial?.diffuse.contents = mask
        plane.firstMaterial?.writesToDepthBuffer = false
        return plane
    }()

    static func footing(count:Int) -> SCNNode {
        let width = CGFloat(count)*0.95+0.28
        let depth:CGFloat = count == 1 ? 1.26 : 1.97
        let plane = SCNPlane(width:width+1.5,height:depth+1.6)
        let bounds = CGRect(x:0,y:0,width:plane.width*120,height:plane.height*120)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let texture = UIGraphicsImageRenderer(size:bounds.size,format:format).image { renderer in
            let c = renderer.cgContext
            let ring = CGRect(x:90,y:96,width:width*120,height:depth*120)
            c.setFillColor(UIColor(red:0.17,green:0.52,blue:0.19,alpha:0.165).cgColor)
            c.fillEllipse(in:ring)
            for i in stride(from:20,through:6,by:-2) {
                c.setStrokeColor(UIColor(red:0.69,green:0.94,blue:0.4,alpha:0.045).cgColor)
                c.setLineWidth(CGFloat(i))
                c.strokeEllipse(in:ring)
            }
            c.setStrokeColor(UIColor(white:1,alpha:0.98).cgColor)
            c.setLineWidth(3.15)
            c.strokeEllipse(in:ring)
            for index in 0..<count {
                c.saveGState()
                let gap = CGFloat(index)-CGFloat(count-1)/2
                c.translateBy(x:bounds.midX+gap*112,y:bounds.midY+abs(gap)*13)
                // Soft contact directly under each sole, separate from the long sun shadow.
                for x in [-23,23] {
                    for step in 0..<10 {
                        let pad = CGFloat(step)*0.77
                        c.setFillColor(UIColor(red:0.105,green:0.06,blue:0.046,alpha:0.125).cgColor)
                        c.fillEllipse(in:CGRect(x:CGFloat(x)-17,y:-14,width:34,height:49).insetBy(dx:-pad,dy:-pad))
                    }
                }
                c.restoreGState()
            }
        }
        plane.firstMaterial?.diffuse.contents = texture
        plane.firstMaterial?.lightingModel = .constant
        plane.firstMaterial?.writesToDepthBuffer = false
        plane.firstMaterial?.transparencyMode = .aOne
        let node = SCNNode(geometry:plane)
        node.eulerAngles.x = -.pi/2
        node.position.y = 0.006
        node.renderingOrder = -1
        node.name = "footing"
        return node
    }
}

struct PlazaScene: UIViewRepresentable {
    #if DEBUG
    static var charactersAvailable: Bool {
        TrailLook.characters.allSatisfy { PlazaAssets.studyMeshes[$0+".head"] != nil }
    }
    #endif
    var cast: [[TrailLook]]
    var focus: Int?
    var preview = false
    var turn: Float = 0
    var travel: Float = 0
    var span: Float = 1
    var first = 0
    var vista: PlazaVista? = nil
    var turns: Float = 0
    var tapped: (Int?) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    final class Stage: SCNView {
        let world = SCNScene()
        let eye = SCNNode()
        let horizon = PlazaHorizon()
        var lights = [SCNNode]()
        var actors = [SCNNode]()
        var cast = [[TrailLook]]()
        var origin = 0
        var selected: Int?
        var moving = false
        var pick: (Int?) -> Void = { _ in }
        var ready = false
        var layoutScene: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            layoutScene?()
        }
        @objc func tap(_ sender: UITapGestureRecognizer) {
            let hits = hitTest(sender.location(in: self), options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            for hit in hits {
                if hit.node.name == "footing" || hit.node.parent?.name == "shadow" { continue }
                var current: SCNNode? = hit.node
                while let node = current {
                    if let index = actors.firstIndex(of: node) { pick(index); return }
                    current = node.parent
                }
            }
            pick(nil)
        }

        func arrange(_ options: PlazaScene) {
            guard bounds.width > 1, bounds.height > 1 else { return }
            let animate = !options.reduceMotion
            let changed = cast != options.cast || animate != moving || origin != options.first
            if changed {
                let old = actors, oldCast = cast, oldOrigin = origin
                let reuse = animate == moving
                origin = options.first
                cast = options.cast
                moving = animate
                actors = cast.enumerated().map { index,looks in
                    let slot = origin + index - oldOrigin
                    if reuse, old.indices.contains(slot),oldCast[slot] == looks { return old[slot] }
                    let group = SCNNode()
                    for (j,look) in looks.enumerated() {
                        var slot = 4*(origin+index)+j
                        #if DEBUG
                        if PlazaDemo.castStudy {
                            slot = looks.count == 1 ? PlazaDemo.soloIndex : (looks.count == 3 ? [0,2,1][j] : [3,0,2,1][j % 4])
                        }
                        #endif
                        group.addChildNode(PlazaAssets.hiker(look, moving: animate, slot:slot, grouped:looks.count > 1))
                    }
                    group.addChildNode(PlazaAssets.footing(count:looks.count))
                    world.rootNode.addChildNode(group)
                    return group
                }
                for stale in old where !actors.contains(stale) { stale.removeFromParentNode() }
            }
            let aspect = Float(bounds.width/bounds.height)
            let focused = options.focus != nil
            let amount = options.focus.flatMap { cast.indices.contains($0) ? cast[$0].count : nil } ?? 1
            let width = max(Float(amount)*1.01 + 0.30, 2.12)
            let base = max(options.preview ? 4.35 : 7.8, 5.25/aspect)
            let pitchWidth = base*aspect
            let height = focused ? max(4.48,width/aspect) : base*options.span
            let pitch: Float = focused ? 0.086 : (options.preview ? 0.37 : 0.39)
            let distance = height / (2*tan(Float.pi*0.105))
            let targetY: Float = focused ? 1.0 + height*0.12 : 1.04 + height*(options.preview ? 0.138 : 0.131)
            horizon.node.isHidden = options.vista == nil
            if let vista = options.vista {
                horizon.update(vista,aspect:aspect,turns:options.turns,span:options.span,focused:focused)
            }
            let angle = options.turns * 2 * Float.pi
            for (i,light) in lights.enumerated() {
                light.light?.temperature = i == 0 ? 6500 : (options.vista?.sunlight ?? 6500)
                let x:Float = i == 1 ? 2 : i == 2 ? 2 : -3
                let z:Float = i == 1 ? 4 : i == 2 ? -3 : -1
                if i > 0 {
                    light.position = SCNVector3(x*cos(angle)+z*sin(angle),i == 2 ? 2 : 3,z*cos(angle)-x*sin(angle))
                    light.look(at:SCNVector3Zero)
                }
            }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = ready && !changed && animate && selected != options.focus ? 0.72 : 0
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            func center(_ i:Int) -> Float {
                let start = i - i%2
                let next = start+1
                let left = Float(cast[start].count+1)
                let other = cast.indices.contains(next) ? Float(cast[next].count+1) : 0
                let shift:Float = i == start ? -other : left
                return pitchWidth * (Float((origin+i)/2) + 0.48*shift/(left+other))
            }
            let xTarget = options.focus.flatMap { cast.indices.contains($0) ? center($0) : nil }
            eye.position = SCNVector3(xTarget ?? options.travel*pitchWidth, targetY + distance*sin(pitch), distance*cos(pitch))
            eye.eulerAngles = SCNVector3(-pitch,0,0)
            for (i,group) in actors.enumerated() {
                let count = cast[i].count
                let start = i - i%2
                let pair = cast.indices.contains(start+1)
                let side: Float = i%2 == 0 ? -1 : 1
                group.opacity = !focused || options.focus == i ? 1 : 0
                let left = cast[start].count
                let right = pair ? cast[start+1].count : 0
                let z = pair && !focused ? side*base*0.044 : 0
                group.position = SCNVector3(center(i),0,z)
                let fit = pitchWidth / Float(left+right+1)
                let size: Float = focused ? 1 : min(fit,options.preview ? 0.79 : 0.91)
                group.scale = SCNVector3(size,size,size)
                for (j,actor) in group.childNodes.prefix(count).enumerated() {
                    let gap = Float(j)-Float(count-1)/2
                    let greet = !focused && count == 1
                    actor.childNode(withName:"greeting",recursively:true)?.isHidden = !greet
                    actor.childNode(withName:"loadout",recursively:true)?.isHidden = greet
                    let z = focused ? -abs(gap)*0.12 : abs(gap)*0.14
                    actor.position = SCNVector3(gap*(focused ? 0.928 : 0.93),0,z)
                    let yaw = focused ? options.turn-gap*0.21-0.074 : -gap*0.54-side*0.16
                    actor.eulerAngles.y = yaw
                    if let shadow = actor.childNode(withName:"shadow",recursively:false) {
                        shadow.eulerAngles.y = angle - atan2(2,3) - yaw
                        shadow.scale.z = options.vista == .cape ? 1.4 : 0.88
                        shadow.opacity = options.vista == .creek ? 0.58 : 0.92
                    }
                }
            }
            selected = options.focus
            ready = true
            SCNTransaction.commit()
        }
    }
    func makeUIView(context: Context) -> Stage {
        let stage = Stage()
        stage.scene = stage.world
        stage.backgroundColor = .clear
        stage.isOpaque = false
        stage.world.background.contents = UIColor.clear
        func light(_ type:SCNLight.LightType, _ color:UIColor, _ power:CGFloat, _ vector:SCNVector3 = SCNVector3(0,0,3)) {
            let source = SCNNode()
            let l = SCNLight()
            l.type = type
            l.color = color
            l.intensity = power
            source.light = l
            source.position = vector
            source.look(at:SCNVector3Zero)
            stage.lights.append(source)
            stage.world.rootNode.addChildNode(source)
        }
        light(.ambient,UIColor(red:0.96,green:0.98,blue:1,alpha:1),640)
        light(.directional,UIColor(red:1,green:0.94,blue:0.87,alpha:1),530,SCNVector3(2,3,4))
        light(.directional,UIColor(red:1,green:0.95,blue:0.81,alpha:1),1540,SCNVector3(2,2,-3))
        light(.directional,UIColor(red:0.71,green:0.83,blue:1,alpha:1),410,SCNVector3(-3,2,-1))
        stage.eye.camera = SCNCamera()
        stage.eye.camera?.zFar = 120
        stage.eye.addChildNode(stage.horizon.node)
        stage.eye.camera?.fieldOfView = 37.8
        stage.eye.camera?.projectionDirection = .vertical
        stage.world.rootNode.addChildNode(stage.eye)
        stage.pointOfView = stage.eye
        stage.antialiasingMode = .multisampling2X
        stage.preferredFramesPerSecond = 30
        stage.addGestureRecognizer(UITapGestureRecognizer(target: stage,action: #selector(Stage.tap)))
        return stage
    }
    func updateUIView(_ stage: Stage, context: Context) {
        stage.pick = tapped
        stage.isPlaying = phase == .active && !reduceMotion
        stage.layoutScene = { [weak stage] in stage?.arrange(self) }
        stage.arrange(self)
    }
    static func dismantleUIView(_ stage: Stage, coordinator: ()) {
        stage.layoutScene = nil
        stage.pick = { _ in }
        stage.isPlaying = false
        stage.scene = nil
    }
}

// A single transparent snapshot per outfit keeps the map free of per-pin render loops.
extension PlazaScene {
    private static let markerCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        return cache
    }()

    @MainActor static func mapMarker(for look: TrailLook, portrait: Bool = false) -> UIImage? {
        var key = [look.hair, look.hat, look.coat, look.gear].map(String.init).joined(separator: "-")
        #if DEBUG
        if let id = look.characterIndex { key = TrailLook.characters[id] }
        #endif
        if portrait { key = "portrait-" + key }
        if let cached = markerCache.object(forKey: key as NSString) { return cached }
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let actor = PlazaAssets.hiker(look, moving: false, slot: 0, grouped: false)
        for name in ["shadow", "greeting"] {
            actor.childNode(withName: name, recursively: true)?.removeFromParentNode()
        }
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        scene.rootNode.addChildNode(actor)
        let camera = SCNNode()
        let lens = SCNCamera()
        lens.usesOrthographicProjection = true
        let (minPoint, maxPoint) = actor.boundingBox
        let height = maxPoint.y - minPoint.y
        guard height > 0 else { return nil }
        let center = SCNVector3(0, minPoint.y + height/2, 0)
        // Orthographic scale is the half-height of the visible area.
        lens.orthographicScale = Double(max(height * 0.575, (maxPoint.x - minPoint.x) * 0.55))
        camera.camera = lens
        camera.position = SCNVector3(0.8, center.y + 1.2, 8)
        camera.look(at: center)
        scene.rootNode.addChildNode(camera)
        func light(_ type: SCNLight.LightType, _ power: CGFloat, _ position: SCNVector3) {
            let source = SCNNode()
            source.light = SCNLight()
            source.light?.type = type
            source.light?.intensity = power
            source.position = position
            source.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(source)
        }
        light(.ambient, 700, SCNVector3(0,0,3))
        light(.directional, 600, SCNVector3(2,3,4))
        light(.directional, 1250, SCNVector3(-2,2,-3))
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        let pixelsPerSide = portrait ? 512 : 192
        let frame = renderer.snapshot(atTime: 0, with: CGSize(width: pixelsPerSide, height: pixelsPerSide), antialiasingMode: .multisampling2X)
        guard let pixels = frame.cgImage else { return nil }
        let image = UIImage(cgImage: pixels, scale: CGFloat(pixels.height)/64, orientation: .up)
        markerCache.setObject(image, forKey: key as NSString)
        return image
    }
}

// A transparent stage per visible group. The scene shares the wardrobe's meshes,
// but has no plaza scenery, controls, hit testing or per-frame SwiftUI updates.
struct TrailCastStage: UIViewRepresentable {
    let cast: [TrailLook?]
    let seed: Int
    let detail: Bool
    var portrait: PortraitMode? = nil
    var yaw: Float = 0
    var animated = true
    var nod = false
    enum PortraitMode { case home, wardrobe }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.preferredFramesPerSecond = detail ? 30 : 20
        view.antialiasingMode = portrait == nil ? .multisampling2X : .multisampling4X
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.projectionDirection = .vertical
        camera.camera?.fieldOfView = 16
        camera.position = SCNVector3(0, 2.12, 8.6)
        camera.look(at: SCNVector3(0, 1.08, 0))
        scene.rootNode.addChildNode(camera)
        view.scene = scene
        view.pointOfView = camera
        func light(_ type: SCNLight.LightType, _ power: CGFloat, _ at: SCNVector3) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = power
            node.position = at
            node.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(node)
        }
        light(.ambient, portrait == nil ? 660 : 760, SCNVector3(0,0,3))
        light(.directional, portrait == nil ? 620 : 710, SCNVector3(2,3,4))
        light(.directional, 1280, SCNVector3(-2,2,-3))
        return view
    }

    final class Coordinator {
        var looks: [TrailLook?] = []
        var seed = -1
        var animated = false
        var nod = false
        let actors = SCNNode()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateUIView(_ view: SCNView, context: Context) {
        let state = context.coordinator
        if portrait != nil {
            state.actors.eulerAngles.y = yaw
            if !animated { view.setNeedsDisplay() }
            if nod && !state.nod && animated {
                state.actors.childNode(withName: "portraitHead", recursively: true)?.runAction(Self.nodAction(), forKey: "saved")
            }
            state.nod = nod
        }
        guard state.looks != cast || state.seed != seed || state.animated != animated else { return }
        let entered = state.looks.isEmpty || (!state.animated && animated)
        state.animated = animated
        state.looks = cast
        state.seed = seed
        if state.actors.parent == nil { view.scene?.rootNode.addChildNode(state.actors) }
        state.actors.childNodes.forEach { $0.removeFromParentNode() }
        for (index, entry) in cast.enumerated() {
            guard let look = entry else { continue }
            let offset = Float(index) - Float(cast.count - 1) * 0.5
            let actor = PlazaAssets.hiker(look, moving: animated, slot: seed + index, grouped: cast.count > 1)
            actor.childNode(withName: "shadow", recursively: false)?.removeFromParentNode()
            if let portrait {
                state.actors.addChildNode(actor)
                actor.eulerAngles.y = portrait == .home ? -0.23 : -0.08
                Self.pose(actor, mode: portrait, gear: look.gear, animate: animated, entered: entered)
                continue
            }
            let wave = look.gear == 0 && (cast.count == 1 || index == 0)
            actor.childNode(withName: "greeting", recursively: true)?.isHidden = !wave
            actor.childNode(withName: "loadout", recursively: true)?.isHidden = wave
            actor.position = SCNVector3(offset * 1.14, 0, -abs(offset) * 0.14)
            actor.eulerAngles.y = -offset * 0.27 - 0.08
            let phase = (seed + index * 5) % 13
            let turn = SCNAction.rotateBy(x: 0, y: offset > 0 ? -0.13 : 0.13, z: 0,
                                          duration: 1.15 + Double(phase) * 0.05)
            turn.timingMode = .easeInEaseOut
            actor.runAction(.repeatForever(.sequence([.wait(duration: Double(phase) * 0.15),
                                                       turn, turn.reversed(), .wait(duration: 1.4)])))
            state.actors.addChildNode(actor)
        }
        view.isPlaying = animated
        view.setNeedsDisplay()
    }

    // Both legs share a mesh. Keep hip vertices fixed, moving each shoe on its own
    // arc so the planted foot stays on the ground during the approach.
    private static func walkIn(_ actor: SCNNode) {
        guard let boots = actor.childNode(withName: "boots", recursively: true),
              let mesh = boots.geometry, let source = mesh.sources(for: .vertex).first,
              source.usesFloatComponents, source.bytesPerComponent == 4,
              source.componentsPerVector == 3 else { return }
        let vertices = source.data.withUnsafeBytes { bytes in
            (0..<source.vectorCount).map { index in
                let start = source.dataOffset + source.dataStride * index
                let point = bytes.loadUnaligned(fromByteOffset: start, as: SIMD3<Float>.self)
                return SCNVector3(point.x, point.y, point.z)
            }
        }
        let morpher = SCNMorpher()
        morpher.targets = [-1 as Float, 1].map { side in
            let step = vertices.map { vertex -> SCNVector3 in
                let strength = min(1, max(0, (0.70 - vertex.y) / 0.48))
                let leading = vertex.x * side > 0
                return SCNVector3(vertex.x, vertex.y + (leading ? 0.105 : 0) * strength,
                                  vertex.z + (leading ? 0.18 : -0.115) * strength)
            }
            return SCNGeometry(sources: [SCNGeometrySource(vertices: step)], elements: mesh.elements)
        }
        boots.morpher = morpher
        for index in 0...1 {
            let step = CAKeyframeAnimation(keyPath: "morpher.weights[\(index)]")
            step.values = index == 0 ? [0, 1, 0, 0, 0] : [0, 0, 0, 1, 0]
            step.keyTimes = [0, 0.23, 0.5, 0.75, 1]
            step.duration = 0.72
            boots.addAnimation(step, forKey: "step\(index)")
        }
    }

    private static func nodAction() -> SCNAction {
        let bend = SCNAction.rotateBy(x: 0.19, y: 0, z: 0, duration: 0.23)
        bend.timingMode = .easeInEaseOut
        return .sequence([bend, bend.reversed()])
    }

    private static func pose(_ actor: SCNNode, mode: PortraitMode, gear: Int, animate: Bool, entered: Bool) {
        let greeting = actor.childNode(withName: "greeting", recursively: true)
        let gearNode = actor.childNode(withName: "loadout", recursively: true)
        let wave = mode == .home && animate && entered
        greeting?.isHidden = !wave
        gearNode?.isHidden = wave
        guard animate else { return }
        let torso = actor.childNode(withName: "torso", recursively: true)
        let head = actor.childNode(withName: "portraitHead", recursively: true)
        let shift = SCNAction.rotateBy(x: 0, y: 0.065, z: 0.022, duration: 1.9)
        shift.timingMode = .easeInEaseOut
        torso?.runAction(.repeatForever(.sequence([shift, shift.reversed(), .wait(duration: 1.8)])))
        if wave {
            // The greeting and equipment are separate, mutually exclusive arm meshes.
            greeting?.runAction(.sequence([.wait(duration: 1.78), .hide()]))
            gearNode?.runAction(.sequence([.wait(duration: 1.78), .unhide()]))
        } else if mode == .wardrobe {
            if entered {
                walkIn(actor)
                let approach = SCNAction.move(to: SCNVector3Zero, duration: 0.72)
                approach.timingMode = .easeOut
                actor.position = SCNVector3(0.18, 0, -1.05)
                actor.runAction(approach)
            }
            if gear == 1 || gear == 3 {
                let lift = SCNAction.moveBy(x: 0, y: gear == 1 ? 0.17 : 0.08, z: 0.045, duration: 0.38)
                lift.timingMode = .easeInEaseOut
                gearNode?.runAction(.sequence([lift, .wait(duration: 0.58), lift.reversed()]))
                if gear == 3 { head?.runAction(.sequence([.wait(duration: 0.28), nodAction()])) }
            } else if gear == 2 {
                torso?.runAction(.sequence([.rotateBy(x: 0.06, y: 0, z: 0, duration: 0.25),
                                            .rotateBy(x: -0.06, y: 0, z: 0, duration: 0.35)]))
            }
        }
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.isPlaying = false
        view.scene = nil
    }
}
