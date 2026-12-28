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
    @Namespace private var photoTransition
    @State private var viewing = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 38

    private var subtitle: String? {
        var labels = [region?.trimmingCharacters(in: .whitespacesAndNewlines)].compactMap { $0 }
        if let elevation = destination.guide?.highestElevationM { labels.append(L10n.ui("最高海拔 {1} m", "\(elevation)")) }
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
                        .accessibilityLabel(L10n.ui("查看{1}相册，第 {2} 张", "\(destination.name)", "\(index + 1)"))
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .matchedTransitionSource(id: 0, in: photoTransition)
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
        .imagePreviewPresentation(isPresented: $viewing, in: photoTransition) {
            DestinationGallery(destination: destination, selection: $photo)
        }
    }
}

struct DestinationPhotoImage<Content: View>: View {
    let url: URL?
    var pixels: Int = 640
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var phase: AsyncImagePhase = .empty
    @State private var displayed: URL?

    var body: some View {
        content(displayed == url ? phase : .empty)
            .task(id: url) {
                guard let url else { return }
                do {
                    let image = try await HikingImagePipeline.shared.image(HikingImagePipeline.external(url, publicPhoto: true), pixels: pixels)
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
            DestinationPhotoImage(url: url, pixels: isCover ? 1280 : 640) { phase in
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
            try? await HikingImagePipeline.shared.image(HikingImagePipeline.external(photos[index], publicPhoto: true), pixels: 144)
        }, placeholder: { index in
            await HikingImagePipeline.shared.localImage(HikingImagePipeline.external(photos[index], publicPhoto: true), pixels: 640)
        }) { index, files in
            let url = photos[index]
            let bytes = try await HikingImagePipeline.shared.bytes(HikingImagePipeline.external(url, publicPhoto: true))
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
                    ShareLink(item: url) { Label(L10n.ui("分享照片"), systemImage: "square.and.arrow.up").labelStyle(.iconOnly) }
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
                            Text(expanded ? L10n.ui("收起") : L10n.ui("展开")).fontWeight(.semibold)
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
