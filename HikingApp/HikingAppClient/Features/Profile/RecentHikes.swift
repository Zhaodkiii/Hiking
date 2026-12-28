import SwiftUI
import CoreLocation

struct RecentHikes: View {
    @ObservedObject var session: HikingRecordingSession
    let openRecording: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.ui("最近徒步")).font(.title2.bold())
                Spacer()
                NavigationLink {
                    HikingHistoryView(session: session, onOpenRecording: openRecording)
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.ui("全部记录"))
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.font(.subheadline).frame(minHeight: 44)
                }
            }
            if session.records.isEmpty {
                ContentUnavailableView {
                    Label(L10n.ui("还没有徒步记录"), systemImage: "figure.hiking")
                } description: {
                    Text(L10n.ui("完成第一次徒步后，轨迹和照片会显示在这里。"))
                } actions: {
                    Button(L10n.ui("去记录"), action: openRecording).buttonStyle(.borderedProminent)
                }
            } else {
                ForEach(session.records.sorted { $0.startedAt > $1.startedAt }.prefix(3)) { record in
                    RecentHikeCard(session: session, record: record, openRecording: openRecording)
                }
            }
        }.padding(.horizontal, 18)
    }
}

private struct RecentHikeCard: View {
    let session: HikingRecordingSession
    let record: HikingSavedRecord
    let openRecording: () -> Void
    @State private var lines: [[CLLocationCoordinate2D]] = []
    @State private var photos: [URL] = []
    @State private var title = ""
    @State private var sync = false
    @Environment(\.hikingActivityCloudSync) private var cloud

    private var destination: some View {
        HikingSavedActivityView(session: session, record: record, onOpenRecording: openRecording)
    }

    private var map: some View {
        ZStack {
            Color.hikingPine.opacity(0.08)
            if lines.isEmpty {
                Label(L10n.ui("无轨迹"), systemImage: "figure.hiking").foregroundStyle(.secondary)
            } else {
                HikingSavedRouteMap(segments: lines, waypoints: [], interactive: false,
                                    onSelect: { _ in }, onCluster: { _ in }, markerClearance: 47)
            }
        }.allowsHitTesting(false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.aspectRatio(1.85, contentMode: .fit)
                .overlay {
                    if photos.isEmpty {
                        NavigationLink { destination } label: { map.contentShape(Rectangle()) }
                    } else {
                        TabView {
                            ForEach(photos, id: \.self) { url in
                                NavigationLink { destination } label: {
                                    GeometryReader { proxy in
                                        HikingWaypointThumbnail(url: url, pixels: 1280)
                                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                                    }
                                }
                            }
                        }.tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .always : .never))
                            .overlay(alignment: .bottomTrailing) {
                                if !lines.isEmpty {
                                    map.frame(width: 76, height: 76).clipShape(.rect(cornerRadius: 16))
                                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white, lineWidth: 2)).padding(12)
                                }
                            }
                    }
                }.clipShape(.rect(cornerRadius: 20))
            HStack(alignment: .top) {
                NavigationLink { destination } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { heading }
                            VStack(alignment: .leading) { heading }
                        }
                        Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline).foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) { metrics }
                            VStack(alignment: .leading) { metrics }
                        }.font(.subheadline.weight(.medium)).monospacedDigit()
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                Menu {
                    NavigationLink { destination } label: { Label(L10n.ui("活动详情"), systemImage: "figure.hiking") }
                    if record.pointCount > 1 {
                        NavigationLink {
                            ActivityRouteBuilder(session: session, record: record, openRecording: openRecording)
                        } label: { Label(L10n.ui("生成线路"), systemImage: "map") }
                    }
                    if cloud != nil {
                        Button(L10n.ui("私密同步"), systemImage: "icloud") { sync = true }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.headline).frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.ui("活动操作"))
            }
        }.buttonStyle(.plain).padding(.bottom, 10)
        .sheet(isPresented: $sync) {
            HikingActivityFileBackup(record: record).padding(24)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .task(id: record.id) {
            let fallback = record.activity == "徒步"
                ? L10n.joining([record.startedAt.formatted(.dateTime.month().day()), L10n.ui("徒步")]) : L10n.ui(record.activity)
            title = (try? session.store?.destination(for: record.id))?.name ?? fallback
            lines = session.segments(for: record).map { line in
                guard line.count > 600 else { return line }
                let step = (line.count + 599) / 600
                return stride(from: 0, to: line.count - 1, by: step).map { line[$0] } + [line[line.count - 1]]
            }
            let review = try? session.review(for: record)
            var ids = review?.photoIDs ?? []
            if let cover = review?.effectiveCoverID {
                ids.removeAll { $0 == cover }
                ids.insert(cover, at: 0)
            }
            photos = ids.compactMap { session.photoURL($0, for: record, thumbnail: true) ?? session.photoURL($0, for: record) }
        }
    }

    @ViewBuilder private var heading: some View {
        Text(title.isEmpty ? record.activity : title).font(.headline)
        if let cloud { ActivitySyncBadge(cloud: cloud, record: record) }
    }

    @ViewBuilder private var metrics: some View {
        Text(String(format: "%.2f km", record.distanceMeters / 1000))
        if record.hasElevation { Label(record.ascentText, systemImage: "arrow.up.right") }
        Label(Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)), systemImage: "clock")
    }
}

private struct ActivitySyncBadge: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    let record: HikingSavedRecord

    private var label: String {
        guard let state = cloud.activityState(for: record), state.ownerID == cloud.accountID else { return L10n.ui("仅本机") }
        if state.hasConflict { return L10n.ui("待核对") }
        if let id = UUID(uuidString: record.id), cloud.uploading.contains(id) { return L10n.ui("同步中") }
        if state.lastError != nil { return L10n.ui("同步失败") }
        if state.isPending { return cloud.isEnabled ? L10n.ui("待同步") : L10n.ui("同步暂停") }
        return state.serverRevision > 0 ? L10n.ui("已同步") : L10n.ui("仅本机")
    }

    var body: some View {
        Text(label).font(.caption).foregroundStyle(.secondary).fixedSize()
    }
}
