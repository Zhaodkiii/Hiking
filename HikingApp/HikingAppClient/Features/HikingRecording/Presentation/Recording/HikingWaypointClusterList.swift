import SwiftUI

struct HikingWaypointGroup: Identifiable {
    let id = UUID()
    let members: [HikingWaypoint]

    var isPhotoGroup: Bool {
        !members.isEmpty && members.allSatisfy { $0.photoURL != nil }
    }
}

struct HikingWaypointClusterDetail: View {
    let group: HikingWaypointGroup

    var body: some View {
        if group.isPhotoGroup {
            HikingWaypointPhotoGrid(waypoints: group.members)
        } else {
            HikingWaypointClusterList(waypoints: group.members)
        }
    }
}

private struct HikingWaypointPhotoGrid: View {
    let waypoints: [HikingWaypoint]
    @Environment(\.dismiss) private var dismiss
    @State private var selection: HikingWaypoint?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(Array(waypoints.reversed())) { point in
                        if let url = point.photoURL {
                            Button { selection = point } label: {
                                Color.clear.aspectRatio(1, contentMode: .fit)
                                    .overlay { HikingWaypointThumbnail(url: url) }
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(point.title)
                        }
                    }
                }
                .padding(12)
            }
            .navigationTitle(L10n.ui("{1} 张沿途照片", "\(waypoints.count)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.ui("完成")) { dismiss() } } }
            .sheet(item: $selection) { HikingWaypointDetail(waypoint: $0) }
        }
    }
}

struct HikingWaypointClusterList: View {
    let waypoints: [HikingWaypoint]
    var title = L10n.ui("此处的标记")
    @Environment(\.dismiss) private var dismiss
    @State private var selection: HikingWaypoint?

    var body: some View {
        NavigationStack {
            List(waypoints.reversed()) { point in
                Button { selection = point } label: {
                    HStack(spacing: 12) {
                        if let url = point.photoURL {
                            HikingWaypointThumbnail(url: url)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                        } else {
                            Image(systemName: point.symbol).frame(width: 48)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(point.title).font(.headline)
                            if !point.note.isEmpty {
                                Text(point.note).font(.subheadline).lineLimit(1)
                            }
                            Text(point.createdAt.formatted(date: .omitted, time: .standard))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight: 48)
                }
                .accessibilityIdentifier("waypoint.row")
            }
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.ui("完成")) { dismiss() } } }
            .sheet(item: $selection) { HikingWaypointDetail(waypoint: $0) }
        }
    }
}
