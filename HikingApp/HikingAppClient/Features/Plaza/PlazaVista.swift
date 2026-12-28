import SceneKit
import SwiftUI

enum PlazaVista: String, CaseIterable {
    case ridge = "雪山草甸"
    case creek = "杉林溪谷"
    case cape = "海岸栈道"
    case lake = "湖畔原景"

    var icon: String {
        switch self {
        case .ridge: "mountain.2.fill"
        case .creek: "tree.fill"
        case .cape: "water.waves"
        case .lake: "leaf.fill"
        }
    }

    var center: Float {
        switch self {
        case .ridge: 0.55
        case .creek: 0.73
        case .cape: 0.236
        case .lake: 0.52
        }
    }
    var texture: String {
        switch self {
        case .ridge: "Vista0"
        case .creek: "Vista1"
        case .cape: "Vista2"
        case .lake: "PlazaPanorama"
        }
    }
    var sunlight: CGFloat {
        switch self {
        case .ridge: 5800
        case .creek: 5100
        case .cape: 3400
        case .lake: 6500
        }
    }
}

// Each background is projected onto the inside of a cylinder concentric
// with the lens. Only its visible arc is tessellated. UV repeat closes the loop.
@MainActor final class PlazaHorizon {
    let node = SCNNode()
    private var installed: PlazaVista?
    private var previousAspect: Float = 0
    private let paint = SCNMaterial()
    private static let cache = NSCache<NSString,UIImage>()

    init() {
        paint.lightingModel = .constant
        paint.diffuse.wrapS = .repeat
        paint.diffuse.wrapT = .clamp
        paint.diffuse.mipFilter = .linear
        paint.isDoubleSided = true
        paint.writesToDepthBuffer = false
        node.renderingOrder = -100
        node.name = "sky"
    }

    // Feather the final few degrees into the start of the next revolution.
    static func seamless(_ vista:PlazaVista) -> UIImage? {
        let key = vista.texture as NSString
        if let img = cache.object(forKey:key) { return img }
        guard let path = Bundle.main.path(forResource:vista.texture,ofType:"png"),
              let image = UIImage(contentsOfFile:path) else { return nil }
        let blend = floor(image.size.width*0.036)
        let w = image.size.width-blend
        let h = image.size.height
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let seam = UIGraphicsImageRenderer(size:CGSize(width:blend,height:h),format:format).image { ctx in
            image.draw(at:.zero)
            let c = ctx.cgContext
            c.setBlendMode(.destinationIn)
            let colors = [UIColor.clear.cgColor,UIColor.black.cgColor] as CFArray
            if let g = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:nil) {
                c.drawLinearGradient(g,start:.zero,end:CGPoint(x:blend,y:0),options:[])
            }
        }
        let panorama = UIGraphicsImageRenderer(size:CGSize(width:w,height:h),format:format).image { _ in
            image.draw(at:CGPoint(x:-blend,y:0))
            seam.draw(at:CGPoint(x:w-blend,y:0))
        }
        cache.setObject(panorama,forKey:key,cost:Int(w*h*4))
        return panorama
    }

    func update(_ vista:PlazaVista,aspect:Float,turns:Float,span:Float,focused:Bool) {
        if installed != vista {
            paint.diffuse.contents = Self.seamless(vista)
            installed = vista
        }
        if previousAspect != aspect {
            previousAspect = aspect
            var points = [SCNVector3]()
            var coords = [CGPoint]()
            var indices = [Int32]()
            let lens = tan(Float.pi*0.105)
            let extent = atan(aspect*lens)
            for i in 0...64 {
                let a = (Float(i)/32-1)*extent
                let u = atan(3.06*tan(a))/(2*Float.pi)
                for sign:Float in [1,-1] {
                    points.append(SCNVector3(48*sin(a),48*lens*sign,-48*cos(a)))
                    coords.append(CGPoint(x:CGFloat(u),y:CGFloat(-0.5*sign)))
                }
                if i>0 {
                    let k = Int32(2*i)
                    indices.append(contentsOf:[k-2,k-1,k,k,k-1,k+1])
                }
            }
            let geo = SCNGeometry(sources:[SCNGeometrySource(vertices:points),SCNGeometrySource(textureCoordinates:coords)],
                                  elements:[SCNGeometryElement(indices:indices,primitiveType:.triangles)])
            geo.materials = [paint]
            node.geometry = geo
        }
        let zoom:Float = focused ? 0.64 : min(1,0.9+0.13*(span-1))
        var uv = SCNMatrix4MakeScale(zoom,zoom,1)
        uv.m41 = vista.center+turns
        uv.m42 = focused ? 0.52 : 0.5
        paint.diffuse.contentsTransform = uv
    }
}
