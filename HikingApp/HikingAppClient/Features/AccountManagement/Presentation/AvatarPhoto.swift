import SwiftUI

@MainActor
enum AvatarImages {
    static func load(_ raw: String?) async -> UIImage? {
        guard let raw, let url = URL(string: raw) else { return nil }
        return try? await HikingImagePipeline.shared.image(HikingImagePipeline.external(url, publicPhoto: false), pixels: 320)
    }
    static func clear() { HikingImagePipeline.shared.clear() }
}

struct AvatarPhoto: View {
    let url: String?
    @State private var image: UIImage?
    @State private var displayed: String?
    var body: some View {
        Color.clear.overlay {
            if let image, displayed == url { Image(uiImage: image).resizable().scaledToFill() }
        }.task(id: url) {
            let value = await AvatarImages.load(url)
            guard !Task.isCancelled else { return }
            image = value
            displayed = url
        }
    }
}
