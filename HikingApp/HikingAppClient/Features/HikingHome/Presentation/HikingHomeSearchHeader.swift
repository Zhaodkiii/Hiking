import SwiftUI

struct HikingHomeSearchHeader: View {
    @Binding var detent: HomePanelStop
    let searchTitle: String
    let search: () -> Void
    let regionTitle: String
    let distance: HomeDistance
    let recordingTitle: String?
    let startRecording: () -> Void
    let selectRegion: () -> Void
    let selectDistance: () -> Void
    let navigate: (HikingHomeDestination) -> Void

    var body: some View {
        VStack(spacing: 6) {
            if let recordingTitle, detent == .map {
                Button(action: startRecording) {
                    Label(recordingTitle, systemImage: "record.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.font(.headline)
            }
            HStack(spacing: 8) {
                Button(action: search) {
                    Label(searchTitle, systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.search")
            }
            // 暂时隐藏
//            ScrollView(.horizontal) {
//                HStack(spacing: 7) {
//                    Button(action: selectRegion) {
//                        HStack(spacing: 4) {
//                            Text(regionTitle)
//                            Image(systemName: "chevron.down").font(.caption2)
//                        }
//                    }.accessibilityIdentifier("hiking.home.region")
//                    Button(action: selectDistance) {
//                        HStack(spacing: 4) {
//                            Text(distance == .all ? "距离" : distance.rawValue)
//                            Image(systemName: "chevron.down").font(.caption2)
//                        }
//                    }.foregroundStyle(distance == .all ? Color.primary : HikingHomeColor.ink)
//                    Button { navigate(.favorites) } label: { Label("收藏", systemImage: "bookmark") }
//                    if detent != .list {
//                        Button("列表", systemImage: "list.bullet") { detent = .list }
//                            .accessibilityIdentifier("hiking.home.explore")
//                    } else {
//                        Button("地图", systemImage: "map") { detent = .map }
//                    }
//                }
//                .font(.subheadline.weight(.medium))
//                .labelStyle(.titleAndIcon)
//                .buttonStyle(.bordered)
//                .tint(.primary)
//                .buttonBorderShape(.capsule)
//                .frame(minHeight: 44)
//            }.scrollIndicators(.hidden)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

}
