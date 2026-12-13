import MapKit
import SwiftUI

struct HikingDestinationDetailCover: View {
    let destination: HikingDestination
    let region: String?
    let height: CGFloat
    @State private var photo = 0
    @State private var viewing = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 38

    private var subtitle: String? {
        let regionName = region?.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = photos
        let current = images.indices.contains(photo) ? images[photo].absoluteString : nil
        let sight = destination.guide?.sights.first { $0.photoUrl == current && $0.photoUrl != nil }
        let labels = [regionName, sight?.name].compactMap { $0 }.filter { !$0.isEmpty }
        return labels.isEmpty ? nil : labels.joined(separator: "　/　")
    }

    private var photos: [URL] {
        (destination.guide?.photos ?? []).compactMap { value in
            guard let url = URL(string: value), url.scheme == "https" else { return nil }
            return url
        }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if photos.isEmpty {
                landscape
            } else {
                gallery(fullScreen: false)
            }
            let shade = Color(red: 0.063, green: 0.145, blue: 0.122)
            LinearGradient(colors: [shade.opacity(0.35), .clear, shade.opacity(0.81)],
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
                if photos.count > 1 {
                    Label("\(photo + 1) / \(photos.count)", systemImage: "photo.on.rectangle")
                        .font(.footnote.weight(.medium))
                        .fixedSize()
                        .padding(.bottom, 3)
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
        .fullScreenCover(isPresented: $viewing) {
            NavigationStack {
                gallery(fullScreen: true)
                    .background(Color.black.ignoresSafeArea())
                    .navigationTitle("\(photo + 1) / \(photos.count)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭", systemImage: "xmark") { viewing = false }
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
    }

    private func gallery(fullScreen: Bool) -> some View {
        TabView(selection: $photo) {
            ForEach(Array(photos.enumerated()), id: \.offset) { index, url in
                GeometryReader { frame in
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable()
                                .aspectRatio(contentMode: fullScreen ? .fit : .fill)
                                .contentShape(Rectangle())
                                .onTapGesture { if !fullScreen { viewing = true } }
                                .accessibilityLabel("\(destination.name)照片 \(index + 1)")
                                .accessibilityAddTraits(fullScreen ? [] : .isButton)
                        case .failure:
                            if fullScreen {
                                ContentUnavailableView("照片暂时无法加载", systemImage: "photo")
                            } else {
                                landscape
                            }
                        default:
                            ProgressView().tint(.white)
                        }
                    }
                    .frame(width: frame.size.width, height: frame.size.height)
                    .background(fullScreen ? Color.black : Color(uiColor: .systemGray))
                    .clipped()
                }
                .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    @ViewBuilder
    private var landscape: some View {
        if let center = destination.center {
            Map(initialPosition: .camera(.init(centerCoordinate: HikingCoordinates.mapPoint(center),
                                               distance: 9_000, pitch: 45)), interactionModes: []) {}
                .mapStyle(.imagery(elevation: .realistic))
                .mapControlVisibility(.hidden)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            ZStack {
                Color(uiColor: .systemGray)
                Image(systemName: "mountain.2.fill").font(.system(size: 68))
                    .foregroundStyle(.white.opacity(0.36)).accessibilityHidden(true)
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
        VStack(alignment: .leading, spacing: 14) {
            if let summary = destination.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary)
                        .lineLimit(expanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                        .background {
                            Text(summary)
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden()
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        }
                    if expanded || fullHeight > visibleHeight + 1 {
                        Button(expanded ? "收起" : "展开") { expanded.toggle() }
                            .font(.callout)
                    }
                }
                .font(.callout)
                .lineSpacing(4)
                .foregroundStyle(.primary.opacity(0.78))
                .padding(.vertical, 21)
            } else {
                Color.clear.frame(height: 15).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 18)
    }
}
