import SwiftUI

@MainActor
enum AvatarImages {
    static func load(_ raw: String?) async -> UIImage? {
        guard let raw, let url = URL(string: raw) else { return nil }
        return try? await HikingImagePipeline.shared.image(HikingImagePipeline.external(url, publicPhoto: false), pixels: 320)
    }
    static func clear() { AvatarUploadPreview.shared.clear(); HikingImagePipeline.shared.clear() }
}

struct AvatarPhoto: View {
    let url: String?
    var owner: AvatarUploadPreview.Scope? = nil
    var look: TrailLook? = nil
    private var preview: UIImage? { owner.flatMap { AvatarUploadPreview.shared.image(url, for: $0) } }
    @State private var image: UIImage?
    @State private var displayed: String?
    var body: some View {
        Color.clear.overlay {
            if let preview { Image(uiImage: preview).resizable().scaledToFill() }
            else if url == nil, let look { TrailAvatarImage(look:look) }
            else if let image, displayed == url { Image(uiImage: image).resizable().scaledToFill() }
        }.task(id: preview == nil ? url : nil) {
            guard preview == nil else { return }
            let value = await AvatarImages.load(url)
            guard !Task.isCancelled else { return }
            image = value
            displayed = url
        }
    }
}

/// A rendered still, shared by identical looks. No running SCNView per list row.
struct TrailAvatarImage: View {
    let look: TrailLook
    @State private var rendered: (TrailLook, UIImage)?
    var body: some View {
        Color.clear.overlay {
            if let (key, image) = rendered, key == look {
                Image(uiImage:image).resizable().scaledToFill()
            }
        }.task(id: look) {
            await Task.yield()
            guard !Task.isCancelled, let image = TrailCastStage.portraitImage(look) else { return }
            rendered = (look,image)
        }
    }
}
