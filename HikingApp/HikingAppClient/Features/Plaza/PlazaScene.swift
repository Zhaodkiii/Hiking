import SceneKit
import SwiftUI

nonisolated struct TrailLook: Codable, Hashable {
    var hair = 0
    var hat = 0
    var coat = 0
    var gear = 0
    var skill = 0
    // Legacy profiles have no style. Resolve once before editing their gear.
    var style: Int?
    var silhouette: Int {
        if let style, Self.presets.indices.contains(style) { return style }
        if hair == 1 { return 1 }
        if hair == 2 { return gear == 3 ? 2 : 3 }
        return 0
    }
    #if DEBUG
    static let characters = ["Carl", "Russell", "Dug", "Kevin"]
    static let characterNames = ["卡尔", "小罗", "道格", "凯文"]
    var character: String?
    var characterIndex: Int? { character.flatMap { Self.characters.firstIndex(of: $0) } }
    #endif

    static let skills = ["徒步", "摄影", "认路", "带队", "观鸟", "露营"]
    static let presets = [
        TrailLook(hair: 0, hat: 0, coat: 0, gear: 2, skill: 3, style: 0),
        TrailLook(hair: 1, hat: 2, coat: 2, gear: 1, skill: 1, style: 1),
        TrailLook(hair: 2, hat: 1, coat: 3, gear: 3, skill: 2, style: 2),
        TrailLook(hair: 2, hat: 1, coat: 1, gear: 0, skill: 0, style: 3),
        TrailLook(hair: 2, hat: 0, coat: 4, gear: 3, skill: 2, style: 4),
        TrailLook(hair: 1, hat: 0, coat: 5, gear: 0, skill: 0, style: 5),
        TrailLook(hair: 0, hat: 0, coat: 1, gear: 2, skill: 3, style: 6)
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
            if name == "camera" || name.hasPrefix("pupils") {
                mat.specular.contents = UIColor(white:0.76,alpha:1)
                mat.shininess = 0.71
            } else if name.hasPrefix("face") || name.hasSuffix("Hands") {
                mat.specular.contents = UIColor(white:0.205,alpha:1)
                mat.shininess = 0.125
            } else if name.hasPrefix("hair") {
                mat.specular.contents = UIColor(red:0.51,green:0.34,blue:0.27,alpha:1)
                mat.shininess = 0.31
            }
            copy.materials = [mat]
            node.name = name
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

    static func studyActor(slot: Int, moving: Bool, grouped: Bool) -> SCNNode? {
        let id = slot % 4
        let name = TrailLook.characters[id]
        guard studyMeshes[name+".head"] != nil else { return nil }
        let root = SCNNode()
        let body = SCNNode()
        let head = SCNNode()
        root.addChildNode(body)
        let chest = SCNNode()
        body.addChildNode(chest)
        chest.addChildNode(head)
        head.name = "portraitHead"
        TrailPerformance.pivot(chest, [SCNVector3(0.48,0.81,0.32), SCNVector3(0,0.54,0),
                                       SCNVector3(0,0.4,0), SCNVector3(0,1.1,0.07)][id])
        let neck = [SCNVector3(0.062,1.19,0.20),SCNVector3(-0.04,1.026,0.08),
                    SCNVector3(0,0.68,0.088),SCNVector3(0,2.031,0.19)][id]
        head.pivot = SCNMatrix4MakeTranslation(neck.x,neck.y,neck.z)
        head.position = neck
        let size: Float = grouped ? [0.84,0.80,0.795,0.708][id] : [0.92,0.91,0.9,0.78][id]
        if grouped { body.position.x = [-0.09,-0.108,0.048,0.035][id] }
        body.scale = SCNVector3(size,size,size)
        body.eulerAngles.y = grouped ? [0.04,-0.12,-0.24,0.62][id] : [0.46,-0.28,-0.49,0.81][id]
        let upper = ["head","hair","nose","glasses","eye","iris","lids","brows","cap","mouth","beak","ears","fleece"]
        for key in studyMeshes.keys where key.hasPrefix(name+".") {
            let part = String(key.dropFirst(name.count+1))
            let mesh = node(key)
            let anchored = ["leftLeg","rightLeg","walker","caneHand","legs","plumage","feathers","tail","body","collar"].contains(part)
            let target = upper.contains(part) ? head : anchored ? body : chest
            expressions(on: mesh,key:key,moving:moving,id:id)
            if moving {
                if part == "iris" {
                    TrailPerformance.glance(mesh, amount: [0.012,0.008,0.012,0][id], rate: [1.06,1,0.68,1][id])
                } else if part == "rightLeg" && id == 1 {
                    TrailPerformance.settle(mesh, hip: SCNVector3(0.155,0.48,0), rate: 0.88)
                } else if part == "waveHand" {
                    TrailPerformance.pivot(mesh,SCNVector3(-0.566,1.047,0.08))
                    mesh.eulerAngles.z = 1.53
                    TrailPerformance.play(mesh, [(0.55,0.1,0.16,1.7),(1.32,0,0.12,1.8),(1.89,0.05,0,-0.19),
                        (2.21,0,0.12,0.18),(2.56,0,0,-0.16),(2.91,0,0.1,0.15),(3.25,0,0,-0.1),
                        (3.85,0,0.05,0.13),(4.9,0.08,0.16,1.58),(7,0,0,1.53)])
                } else if part == "pack" {
                    TrailPerformance.pivot(mesh,SCNVector3(0,0.89,-0.25))
                    TrailPerformance.play(mesh, [(0.43,-0.09,0,0.02),(0.82,0.06,0,-0.02),(1.37,0,0,0),(7.39,0,0,0)])
                } else if part == "tail" {
                    TrailPerformance.pivot(mesh,SCNVector3(0,0.167,-0.32))
                    TrailPerformance.play(mesh, [(0.27,0,0.22,0.47),(0.56,0,-0.12,0),(0.81,0,0.16,0.33),(1.13,0,0,0),(1.84,0,0,0)])
                }
            }
            if let mat = mesh.geometry?.firstMaterial {
                if ["suit","pack","cap","leftLeg","rightLeg","hair","fleece","ears"].contains(part) {
                    mat.specular.contents = UIColor(white:0.065,alpha:1)
                    mat.shininess = 0.11
                } else if ["head","nose","restHand","waveHand","caneHand"].contains(part) && id < 2 {
                    mat.specular.contents = UIColor(red:0.16,green:0.104,blue:0.094,alpha:1)
                    mat.shininess = 0.085
                } else if ["eye","iris","glasses"].contains(part) {
                    mat.shininess = 0.68
                }
            }
            target.addChildNode(mesh)
        }
        if moving {
            TrailPerformance.expedition(id: id, chest: chest, head: head, grouped: grouped)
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
        let style = look.silhouette
        func tailored(_ name: String, tint: UIColor? = nil) -> SCNNode {
            let key = name + String(style)
            let piece = node(meshes[key] == nil ? name : key, tint: tint)
            piece.name = name
            return piece
        }
        let build = [SCNVector3(1.035,1.015,1.025), SCNVector3(0.94,0.97,0.97),
                     SCNVector3(0.965,1.058,1), SCNVector3(0.98,0.912,0.98),
                     SCNVector3(0.78,0.952,0.85), SCNVector3(0.8,0.92,0.83),
                     SCNVector3(0.964,0.97,0.96)][style]
        root.scale = build
        let rise: Float = [0,0,0,0,0.33,0.28,0.21][style]
        let boots = tailored("boots")
        boots.name = "boots"
        root.addChildNode(boots)
        let other = tailored("rightBoot")
        root.addChildNode(other)
        let rate = [1.11, 0.97, 1.21, 0.86, 1.05, 0.82, 1.25][style] + Double(slot % 5)*0.013
        if moving { TrailPerformance.settle(other, hip: SCNVector3(0.145,0.71+rise,0), rate: rate, delay: [0.3,0.87,2.96,0,1.7,0.35,2.12][style]) }
        let torso = SCNNode()
        torso.name = "torso"
        TrailPerformance.pivot(torso, SCNVector3(0,0.78,0))
        torso.position.y += rise
        root.addChildNode(torso)
        let pose = [1:"hold", 2:"grip", 3:"hold"][look.gear] ?? "bare"
        torso.addChildNode(tailored("coat",tint:look.tint))
        torso.addChildNode(tailored("body"))
        torso.addChildNode(tailored("trim"))
        let skin = [0xf5c7a8,0xffeee3,0xe9c6aa,0xffdac4,0xffebe6,0xc89678,0xe9c3a3][style]
        let complexion = UIColor(red: CGFloat(skin >> 16)/255, green: CGFloat(skin >> 8 & 255)/255,
                                 blue: CGFloat(skin & 255)/255, alpha: 1)
        let gear = SCNNode()
        gear.name = "loadout"
        torso.addChildNode(gear)
        gear.addChildNode(node(pose+"Sleeves",tint:look.tint))
        gear.addChildNode(node(pose+"Hands",tint:complexion))
        if pose == "hold" {
            let shoulders = node("shoulders",tint:look.tint)
            torso.addChildNode(shoulders)
            TrailPerformance.pivot(shoulders,SCNVector3(0,1.182,0.012))
            if moving {
                let angle: Float = look.gear == 1 ? -1.57 : -0.51
                TrailPerformance.play(shoulders,[(1.15,0,0,0),(1.43,0.08,0,0),(2.08,angle,0,0),
                    (3.35,angle,0,0),(4.19,0,0,0),(7,0,0,0)],rate:rate)
            }
        }
        let greeting = SCNNode()
        greeting.name = "greeting"
        torso.addChildNode(greeting)
        let arm = node("waveShoulder",tint:look.tint)
        let forearm = node("waveSleeves",tint:look.tint)
        let palm = node("waveHands",tint:complexion)
        TrailPerformance.pivot(arm, SCNVector3(-0.237,1.183,0))
        TrailPerformance.pivot(forearm, SCNVector3(-0.55,1.251,0.003))
        TrailPerformance.pivot(palm, SCNVector3(-0.68,1.489,0.044))
        greeting.addChildNode(arm)
        arm.addChildNode(forearm)
        forearm.addChildNode(palm)
        greeting.addChildNode(node("restSleeves",tint:look.tint))
        greeting.addChildNode(node("restHands",tint:complexion))
        if moving && look.gear == 0 {
            TrailPerformance.greet(arm: arm, forearm: forearm, palm: palm, rate: rate)
        }
        if let prop = [1:"camera", 2:"pole", 3:"map"][look.gear] {
            gear.addChildNode(prop == "pole" ? tailored(prop) : node(prop))
        }
        let head = SCNNode()
        head.name = "portraitHead"
        head.pivot = SCNMatrix4MakeTranslation(0,1.548,0)
        head.position.y = 1.548
        head.eulerAngles.y = 0.082
        head.eulerAngles.z = look.hair == 2 ? 0.066 : -0.03
        torso.addChildNode(head)
        head.scale = [SCNVector3(1.06,0.99,1.02),SCNVector3(0.93,1.02,1),
                      SCNVector3(0.9,1.09,1.01),SCNVector3(1.09,1.04,1.06),
                      SCNVector3(0.76,0.87,0.86),SCNVector3(0.81,0.89,0.89),
                      SCNVector3(0.89,0.93,0.94)][style]
        if style == 2 { head.addChildNode(node("spectacles")) }
        let eyes = tailored("eyes")
        eyes.pivot = SCNMatrix4MakeTranslation(0,1.552,0)
        eyes.position.y = 1.552
        head.addChildNode(eyes)
        let pupils = tailored("pupils")
        eyes.addChildNode(pupils)
        head.addChildNode(tailored("face", tint:complexion))
        head.addChildNode(tailored("smile"))
        head.addChildNode(tailored("brows"))
        let hairName = (look.hat == 0 ? "" : "covered") + "hair" + String(look.hair)
        if style >= 4 {
            head.addChildNode(tailored("features"))
            if look.hat == 0 && look.hair == TrailLook.presets[style].hair {
                head.addChildNode(tailored("cut"))
            } else {
                head.addChildNode(node(hairName))
            }
        } else { head.addChildNode(node(hairName)) }
        if look.hat == 1 {
            head.addChildNode(node("cap", tint: look.tint))
            head.addChildNode(node("capBadge"))
        } else if look.hat == 2 { head.addChildNode(node("hat")) }
        if moving {
            let delay = Double((slot*7+look.gear*3)%13)*0.11
            TrailPerformance.hike(look, head: head, chest: torso, gear: gear, rate: rate)
            TrailPerformance.glance(pupils, amount: [1,3].contains(look.gear) ? 0.007 : -0.007, rate: rate)
            if let smile = head.childNode(withName: "smile", recursively: false) {
                TrailPerformance.pivot(smile,SCNVector3(0,1.458,0))
                let laugh = CAKeyframeAnimation(keyPath:"scale.y")
                laugh.values = [[0.58,0.35,0.67,1.12,0.69,0.58], [0.81,0.91,0.39,0.41,1.16,0.81],
                                [0.68,0.84,0.45,0.34,0.91,0.68], [0.95,1.17,0.67,0.41,0.82,0.95],
                                [0.81,0.42,0.51,0.72,1.04,0.81], [0.64,1.12,0.78,0.42,0.95,0.64],
                                [0.53,0.69,0.57,0.94,0.81,0.53]][style]
                laugh.keyTimes = [0,0.16,0.37,0.49,0.66,1]
                laugh.duration = 6.3*rate
                laugh.repeatCount = .infinity
                smile.addAnimation(laugh, forKey:"laugh")
            }
            if let brows = head.childNode(withName:"brows",recursively:false) {
                TrailPerformance.play(brows,[(0.49,0,0.017,0),(1.5,0,0,0),(3.4,0,-0.007,0),(4.1,0,0.012,0),(5,0,0,0)],rate:rate,translate:true)
            }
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
                    let greet = cast[i][j].gear == 0
                    actor.childNode(withName:"greeting",recursively:true)?.isHidden = !greet
                    actor.childNode(withName:"loadout",recursively:true)?.isHidden = greet
                    let z = focused ? -abs(gap)*0.12 : abs(gap)*0.14
                    actor.position = SCNVector3(gap*(focused ? 0.928 : 0.93),0,z)
                    let yaw = focused ? options.turn + (count == 1 ? -0.16 : -gap*0.36 + (j%2 == 0 ? 0.07 : -0.16)) : -gap*0.49-side*0.31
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
        light(.ambient,UIColor(red:0.94,green:0.96,blue:1,alpha:1),480)
        light(.directional,UIColor(red:1,green:0.94,blue:0.87,alpha:1),710,SCNVector3(-3,4,4))
        light(.directional,UIColor(red:1,green:0.95,blue:0.81,alpha:1),1160,SCNVector3(2,2,-3))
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
        var key = [look.hair, look.hat, look.coat, look.gear, look.silhouette].map(String.init).joined(separator: "-")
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
        makeCanvas()
    }

    func makeCanvas() -> SCNView {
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
        light(.ambient, 515, SCNVector3(0,0,3))
        light(.directional, 735, SCNVector3(-3,4,4))
        light(.directional, 1130, SCNVector3(3,2,-3))
        light(.directional, 225, SCNVector3(2,0.5,3))
        return view
    }

    static func mapCanvas(for look: TrailLook) -> SCNView {
        let view = TrailCastStage(cast:[look], seed:0, detail:false).makeCanvas()
        let actor = PlazaAssets.hiker(look, moving:true, slot:0, grouped:false)
        configureArms(actor, gear:look.gear)
        actor.childNode(withName:"shadow", recursively:false)?.removeFromParentNode()
        actor.eulerAngles.y = look.gear == 1 ? 0.37 : -0.36
        #if DEBUG
        if let index = look.characterIndex {
            actor.eulerAngles.y = [0.09,-0.15,0.06,0.04][index]
        }
        #endif
        view.scene?.rootNode.addChildNode(actor)
        let height = actor.boundingBox.max.y
        let center = SCNVector3(0,height * 0.51,0)
        if let camera = view.pointOfView {
            camera.camera?.usesOrthographicProjection = true
            camera.camera?.orthographicScale = Double(max(0.85,height * 0.606))
            camera.position = SCNVector3(0,center.y + 1.22,8)
            camera.look(at:center)
        }
        view.isPlaying = true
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
                Self.configureArms(actor, gear: look.gear)
                continue
            }
            let wave = look.gear == 0
            actor.childNode(withName: "greeting", recursively: true)?.isHidden = !wave
            actor.childNode(withName: "loadout", recursively: true)?.isHidden = wave
            actor.position = SCNVector3(offset * 1.14, 0, -abs(offset) * 0.14)
            actor.eulerAngles.y = -offset * 0.39 + (index % 2 == 0 ? -0.17 : 0.21)
            let phase = (seed + index * 5) % 13
            let turn = SCNAction.rotateBy(x: 0, y: offset > 0 ? -0.13 : 0.13, z: 0,
                                          duration: 1.15 + Double(phase) * 0.05)
            turn.timingMode = .easeInEaseOut
            if animated {
                actor.runAction(.repeatForever(.sequence([.wait(duration: Double(phase) * 0.15),
                                                           turn, turn.reversed(), .wait(duration: 1.4)])))
            }
            state.actors.addChildNode(actor)
        }
        view.isPlaying = animated
        view.setNeedsDisplay()
    }

    private static func nodAction() -> SCNAction {
        let bend = SCNAction.rotateBy(x: 0.19, y: 0, z: 0, duration: 0.23)
        bend.timingMode = .easeInEaseOut
        return .sequence([bend, bend.reversed()])
    }

    private static func configureArms(_ actor: SCNNode, gear: Int) {
        let greeting = actor.childNode(withName: "greeting", recursively: true)
        let gearNode = actor.childNode(withName: "loadout", recursively: true)
        greeting?.isHidden = gear != 0
        gearNode?.isHidden = gear == 0
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.isPlaying = false
        view.scene = nil
    }
}

extension TrailCastStage {
    private static let portraits: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        return cache
    }()

    /// Shoulder portrait with a separate expression, framing and light rig.
    @MainActor static func portraitImage(_ look: TrailLook) -> UIImage? {
        let style = look.silhouette
        var key = "\(style)-\(look.coat)-\(look.hair)-\(look.hat)-\(look.gear)"
        #if DEBUG
        if let id = look.characterIndex { key = TrailLook.characters[id] }
        #endif
        if let image = portraits.object(forKey: key as NSString) { return image }
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let actor = PlazaAssets.hiker(look, moving:false, slot:0, grouped:false)
        guard let head = actor.childNode(withName:"portraitHead", recursively:true) else { return nil }
        for name in ["greeting","shadow","loadout"] {
            actor.childNode(withName:name, recursively:true)?.removeFromParentNode()
        }
        let scene = SCNScene()
        scene.rootNode.addChildNode(actor)
        let side: Float = style.isMultiple(of: 2) ? 1 : -1
        if let smile = head.childNode(withName:"smile", recursively:false) {
            TrailPerformance.pivot(smile, SCNVector3(0,1.458,0.304))
            smile.scale = SCNVector3(1.09,style == 4 ? 0.78 : 1.09,1)
            head.eulerAngles = SCNVector3(-0.035,side*0.19,-side*0.103)
            head.childNode(withName:"pupils",recursively:true)?.position.x = -side*0.007
            head.childNode(withName:"brows",recursively:true)?.position.y = 0.007
        }
        // Frame from the facial landmark. The head bounds also include the
        // braids, hat brim and backpack straps, which would bias the crop.
        let eyeLine: Float = [1.56,1.56,1.56,1.56,1.88,1.83,1.757][style]
        var target = SCNVector3(0,eyeLine*actor.scale.y,0.24)
        var radius: Float = actor.scale.y*head.scale.y*0.485
        if look.hat != 0 { radius = max(radius,actor.scale.y*head.scale.y*0.535) }
        if look.hair == 1 && look.hat == 0 && style == 5 {
            target.y += 0.035
            radius += 0.028
        }
        target.y += radius * 0.195
        if let torso = actor.childNode(withName:"torso", recursively:true) {
            torso.childNode(withName:"shoulders",recursively:true)?.isHidden = true
            torso.childNode(withName:"body",recursively:false)?.isHidden = true
            torso.addChildNode(PlazaAssets.node("bareSleeves",tint:look.tint))
        }
        if [3,5].contains(style), let eyes = head.childNode(withName:"eyes",recursively:false) {
            eyes.isHidden = true
            head.addChildNode(PlazaAssets.node("wink"+String(style)))
        }
        #if DEBUG
        if let id = look.characterIndex {
            target = [SCNVector3(0.18,1.33,0.23), SCNVector3(-0.089,1.22,0.16),
                      SCNVector3(-0.10,0.72,0.24), SCNVector3(0.12,1.58,0.19)][id]
            radius = [0.595,0.50,0.526,0.44][id]
        }
        #endif
        target.y -= radius * 0.1
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = Double(radius)
        camera.position = SCNVector3(target.x,target.y+0.27,6)
        camera.look(at:target)
        scene.rootNode.addChildNode(camera)
        func light(_ type: SCNLight.LightType, _ power: CGFloat, _ x: Float, _ y: Float, _ z: Float) {
            let source = SCNNode()
            source.light = SCNLight()
            source.light?.type = type
            source.light?.intensity = power
            source.position = SCNVector3(x,y,z)
            source.look(at:target)
            scene.rootNode.addChildNode(source)
        }
        light(.ambient,530,0,2,3)
        light(.directional,740,-3,4,4)
        light(.directional,1150,2,4,-2)
        light(.directional,225,2,1,3)
        let renderer = SCNRenderer(device:device,options:nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        let size = CGSize(width:320,height:320)
        let frame = renderer.snapshot(atTime:0,with:size,antialiasingMode:.multisampling4X)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size:size,format:format).image { output in
            let hue: CGFloat = [0.45,0.09,0.16,0.56,0.635,0.034,0.49][style]
            let colors = [UIColor(hue:hue,saturation:0.17,brightness:1,alpha:1).cgColor,
                          UIColor(hue:hue,saturation:0.5,brightness:0.82,alpha:1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors:colors as CFArray,locations:nil) {
                output.cgContext.drawLinearGradient(gradient,start:.zero,end:CGPoint(x:195,y:305),options:.drawsAfterEndLocation)
            }
            frame.draw(at:.zero)
        }
        portraits.setObject(image, forKey:key as NSString)
        return image
    }
}
