import SwiftUI

extension HikingDestination {
    var galleryPhotos: [URL] {
        let candidates = (guide?.photos ?? []) + (guide?.sights.compactMap(\.photoUrl) ?? [])
        var used = Set<URL>()
        return candidates.compactMap { value in
            guard let url = URL(string: value), url.scheme?.lowercased() == "https",
                  used.insert(url).inserted else { return nil }
            return url
        }
    }
}

struct HikingDestinationDetailCover: View {
    let destination: HikingDestination
    let region: String?
    let height: CGFloat
    @State private var photo = 0
    @State private var viewing = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 38

    private var subtitle: String? {
        var labels = [region?.trimmingCharacters(in: .whitespacesAndNewlines)].compactMap { $0 }
        if let elevation = destination.guide?.highestElevationM { labels.append("最高海拔 \(elevation) m") }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }

    var body: some View {
        let photos = destination.galleryPhotos
        ZStack(alignment: .bottomLeading) {
            if photos.isEmpty {
                DestinationPhoto(url: nil, isCover: true)
            } else {
                TabView(selection: $photo) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { index, url in
                        Button { viewing = true } label: {
                            DestinationPhoto(url: url, isCover: true).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看\(destination.name)相册，第 \(index + 1) 张")
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            LinearGradient(colors: [.black.opacity(0.25), .clear, .black.opacity(0.65)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(destination.name)
                        .font(.system(size: min(titleSize, 55), weight: .bold))
                        .lineLimit(3)
                        .minimumScaleFactor(0.65)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.callout.weight(.medium)).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if !photos.isEmpty {
                    Label("\(photo + 1)/\(photos.count)", systemImage: "photo")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .fixedSize()
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.38), in: .capsule)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 19).padding(.bottom, 17)
            .allowsHitTesting(false)
        }
        .frame(height: height)
        .clipped()
        .onChange(of: photos) {
            photo = 0
            viewing = false
        }
        .imagePreviewPresentation(isPresented: $viewing) {
            DestinationGallery(destination: destination, selection: $photo)
        }
    }
}

/// Shared by the cover, gallery, sights and route cards. Keep decoded public
/// photos bounded and reuse a single download when multiple views request one.
@MainActor private enum DestinationPhotos {
    static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    static var requests: [URL: Task<UIImage, Error>] = [:]

    static func data(_ url: URL) async throws -> Data {
        guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard response.url?.scheme == "https", (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    static func load(_ url: URL) async throws -> UIImage {
        guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        if let pending = requests[url] { return try await pending.value }
        let request = Task<UIImage, Error> {
            let data = try await Self.data(url)
            guard let source = UIImage(data: data),
                  let image = await source.byPreparingThumbnail(ofSize: CGSize(width: 1800, height: 1800))
            else { throw URLError(.cannotDecodeContentData) }
            cache.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height) * 4)
            return image
        }
        requests[url] = request
        defer { requests[url] = nil }
        return try await request.value
    }
}

struct DestinationPhotoImage<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var phase: AsyncImagePhase = .empty
    @State private var displayed: URL?

    var body: some View {
        content(displayed == url ? phase : .empty)
            .task(id: url) {
                guard let url else { return }
                do {
                    let image = try await DestinationPhotos.load(url)
                    guard !Task.isCancelled else { return }
                    phase = .success(Image(uiImage: image))
                } catch {
                    guard !Task.isCancelled else { return }
                    phase = .failure(error)
                }
                displayed = url
            }
    }
}

struct DestinationPhoto: View {
    let url: URL?
    var isCover = false

    var body: some View {
        Color(uiColor: .secondarySystemBackground).overlay {
            DestinationPhotoImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else if isCover {
                    Image("HikingHomeHero").resizable().scaledToFill()
                } else if url == nil || phase.error != nil {
                    Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }.clipped().accessibilityHidden(true)
    }
}

struct DestinationGallery: View {
    let destination: HikingDestination
    @Binding var selection: Int

    var body: some View {
        let photos = destination.galleryPhotos
        UnifiedFilePreview(count: photos.count, startIndex: selection, onSelection: { selection = $0 },
                           thumbnail: { index in
            let image = try? await DestinationPhotos.load(photos[index])
            return await image?.byPreparingThumbnail(ofSize: CGSize(width: 144, height: 144))
        }) { index, files in
            let url = photos[index]
            let bytes = try await DestinationPhotos.data(url)
            let sight = destination.guide?.sights.first { $0.photoUrl == url.absoluteString }
            return try await files.image(data: bytes, title: sight?.name ?? destination.name)
        }
        .safeAreaInset(edge: .bottom) {
            if photos.indices.contains(selection) {
                let url = photos[selection]
                HStack {
                    if let sight = destination.guide?.sights.first(where: { $0.photoUrl == url.absoluteString }) {
                        VStack(alignment: .leading) {
                            Text(sight.name).font(.headline)
                            if let description = sight.description { Text(description).font(.subheadline).lineLimit(3) }
                        }
                    }
                    Spacer()
                    ShareLink(item: url) { Label("分享照片", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) }
                }.padding()
            }
        }
    }
}

struct HikingDestinationDetailOverview: View {
    let destination: HikingDestination
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        if let summary = destination.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(summary)
                    .lineLimit(expanded ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                    .background {
                        Text(summary)
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if expanded || fullHeight > visibleHeight + 1 {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? "收起" : "展开").fontWeight(.semibold)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
                        }.fixedSize().frame(minHeight: 44)
                    }
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 18).padding(.vertical, 4)
            .frame(minHeight: 46)
        } else {
            Color.clear.frame(height: 15).accessibilityHidden(true)
        }
    }
}
