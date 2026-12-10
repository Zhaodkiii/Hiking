import SwiftUI

struct HikingHistoryView: View {
    @ObservedObject var session: HikingRecordingSession
    let onOpenRecording: () -> Void
    @State private var pendingDelete: HikingSavedRecord?
    @State private var deleteFailed = false

    var body: some View {
        Group {
            if session.records.isEmpty {
                ContentUnavailableView("暂无徒步记录", systemImage: "figure.hiking",
                                       description: Text("结束活动后，记录会保存在这台设备上。"))
            } else {
                List(session.records, id: \.id) { record in
                    NavigationLink {
                        HikingSavedActivityView(session: session, record: record, onOpenRecording: onOpenRecording)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.activity).font(.headline)
                            Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                            Text("\(String(format: "%.2f", record.distanceMeters / 1000)) km · \(Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)))")
                        }.font(.subheadline)
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { pendingDelete = record }
                    }
                }
            }
        }.navigationTitle("本地徒步记录")
            .confirmationDialog("删除这次徒步记录？", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ), titleVisibility: .visible, presenting: pendingDelete) { record in
                Button("删除活动、轨迹、评价及照片", role: .destructive) { deleteFailed = !session.delete(record) }
                Button("取消", role: .cancel) {}
            }
            .alert("删除失败", isPresented: $deleteFailed) { Button("好") {} } message: {
                Text(session.locationMessage ?? "请稍后再试。")
            }

    }
}
