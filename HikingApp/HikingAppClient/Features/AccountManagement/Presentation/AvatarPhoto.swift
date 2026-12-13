import SwiftUI

@MainActor
enum AvatarImages {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 150
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    private static var generation = UUID()
    private static let session = URLSession(configuration: .ephemeral)
    static func load(_ raw: String?) async -> UIImage? {
        let epoch = generation
        guard let raw, let url = URL(string: raw), url.scheme == "https" else { return nil }
        let key = (url.path.contains("/avatars/ready/") ? (url.host ?? "") + url.path : raw) as NSString
        if let value = cache.object(forKey: key) { return value }
        guard let (data, response) = try? await session.data(from: url), !Task.isCancelled, generation == epoch,
              (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              data.count <= 2097152, let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4)
        return image
    }
    static func clear() {
        generation = UUID()
        cache.removeAllObjects()
    }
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
