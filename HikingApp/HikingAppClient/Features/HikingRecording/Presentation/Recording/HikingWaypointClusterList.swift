import SwiftUI

struct HikingWaypointGroup: Identifiable {
    let id = UUID()
    let members: [HikingWaypoint]
}

struct HikingWaypointClusterList: View {
    let waypoints: [HikingWaypoint]
    var title = "此处的标记"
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
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .sheet(item: $selection) { HikingWaypointDetail(waypoint: $0) }
        }
    }
}
