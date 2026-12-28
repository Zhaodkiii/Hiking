import SwiftUI
import CoreLocation
import SQLite3

struct HikingTrackAuditView: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    @State private var preview: TrackAudit?
    @State private var diagnostic: HikingFixJournal.Summary?
    @State private var message: String?
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let preview {
                Section(L10n.ui("已保存的定位点")) {
                    LabeledContent(L10n.ui("点数"), value: String(record.pointCount))
                    LabeledContent(L10n.ui("分段"), value: String(preview.segmentCount))
                    LabeledContent(L10n.ui("段内间隔 ≥ 30 秒"), value: String(preview.gaps))
                    LabeledContent(L10n.ui("最长段内间隔"), value: L10n.ui("{1} 秒", "\(Int(preview.maxGap))"))
                    ForEach(preview.counts.keys.sorted(), id: \.self) { key in
                        LabeledContent(TrackAudit.labels[key] ?? key, value: String(preview.counts[key] ?? 0))
                    }
                }
                Section(L10n.ui("按已保存点重算 · 版本 {1}", "\(HikingTrackHeader.currentStatsVersion)")) {
                    comparison(L10n.ui("里程"), record.distanceMeters, preview.header.distance)
                    if record.hasElevation {
                        comparison(L10n.ui("爬升"), record.ascentMeters, preview.header.ascent)
                        comparison(L10n.ui("下降"), record.descentMeters, preview.header.descent)
                    }
                    if let moving = preview.header.movingSeconds, record.pointCount > 1 {
                        LabeledContent(L10n.ui("移动时间"), value: L10n.ui("{1} 秒", "\(Int(moving))"))
                    }
                    Text(L10n.ui("保留原始分段，空档和已过滤的定位点无法恢复。"))
                        .font(.footnote).foregroundStyle(.secondary)
                    if preview.canApply {
                        Button(L10n.ui("应用重算结果")) { confirming = true }
                    } else {
                        Text(L10n.ui("云端关联、导入段或样本不足的活动仅支持预览。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let diagnostic {
                Section(L10n.ui("原始定位诊断 · 仅本机")) {
                    if diagnostic.replayCount > 1 {
                        LabeledContent(L10n.ui("原始点回放 · 保留点数"), value: String(diagnostic.replayCount))
                        comparison(L10n.ui("里程"), record.distanceMeters, diagnostic.replayDistance)
                        if record.hasElevation { comparison(L10n.ui("爬升"), record.ascentMeters, diagnostic.replayAscent) }
                        LabeledContent(L10n.ui("回放移动时间"), value: Duration.seconds(Int(diagnostic.replayMoving)).formatted(.time(pattern: .hourMinuteSecond)))
                        Text(L10n.ui("仅预览本机日志覆盖的时段，缺失批次可能影响结果。不会修改活动、航点或照片位置。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent(L10n.ui("回调批次"), value: String(diagnostic.batches))
                    LabeledContent(L10n.ui("定位输入"), value: String(diagnostic.inputs))
                    LabeledContent(L10n.ui("最长回调延迟"), value: String(format: L10n.ui("%.1f 秒"), diagnostic.maxDelay))
                    LabeledContent(L10n.ui("写入失败批次"), value: String(diagnostic.failed))
                    LabeledContent(L10n.ui("未记录诊断的批次"), value: String(diagnostic.dropped))
                }
            }
            Button(L10n.ui("清除本次原始定位诊断"), role: .destructive) {
                if let store = session.store {
                    HikingFixJournal.clear(in: store.directory, activity: record.id)
                    diagnostic = nil
                    message = L10n.ui("已请求清理本地诊断文件。")
                }
            }
            if let message { Text(message).font(.footnote) }
        }
        .navigationTitle(L10n.ui("轨迹质量与重算"))
        .toolbar { Button(L10n.ui("完成")) { dismiss() } }
        .task {
            do {
                guard let store = session.store else { throw HikingOSSFileError.unavailable }
                preview = try store.audit(record)
                diagnostic = try await HikingFixJournal.summary(in: store.directory, activity: record.id)
            } catch { message = error.localizedDescription }
        }
        .confirmationDialog(L10n.ui("更新本地活动统计并保留原摘要？"), isPresented: $confirming, titleVisibility: .visible) {
            Button(L10n.ui("确认更新")) {
                do {
                    guard let preview, let store = session.store else { return }
                    try store.applyAudit(preview, to: record)
                    session.reloadVisibleRecords()
                    dismiss()
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func comparison(_ label: String, _ before: Double, _ after: Double) -> some View {
        LabeledContent(label, value: String(format: L10n.ui("%.1f → %.1f 米"), before, after))
    }
}

private struct TrackAudit {
    static let labels = ["accepted": L10n.ui("接受点"), "timestamp": L10n.ui("时间无效或重复"), "accuracy": L10n.ui("精度或坐标异常"),
                         "noise": L10n.ui("低位移样本"), "jump": L10n.ui("孤立跳变"), "unconfirmed": L10n.ui("未确认样本")]
    var header: HikingTrackHeader
    var counts: [String: Int] = [:]
    var segmentCount = 0
    var gaps = 0
    var maxGap = 0.0
    var canApply = false
}

private extension HikingTrackStore {
    func audit(_ record: HikingSavedRecord) throws -> TrackAudit {
        guard try records(matching: record.id).first != nil else { throw HikingOSSFileError.unavailable }
        var report = TrackAudit(header: HikingTrackHeader(activity: record.activity))
        var previous: CLLocation?
        var metrics = HikingSegmentMetrics()
        var segment: Int?
        var imported = false
        var points = 0
        try query("""
            SELECT f.segment, f.lat, f.lon, f.altitude, f.hacc, f.vacc,
                   CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END, s.start_reason
            FROM fix f LEFT JOIN fix_measurement m ON m.hike=f.hike AND m.stamp=f.stamp
            LEFT JOIN hike_segment s ON s.hike=f.hike AND s.segment=f.segment
            WHERE f.hike=? ORDER BY f.stamp
            """, [.text(record.id)]) { row in
            let next = Int(sqlite3_column_int(row, 0))
            if segment != next {
                segment = next
                previous = nil
                metrics = HikingSegmentMetrics()
                report.segmentCount += 1
            }
            if sqlite3_column_type(row, 7) != SQLITE_NULL && Self.text(row, 7) == "imported" { imported = true }
            let hasTime = sqlite3_column_type(row, 6) != SQLITE_NULL
            if !hasTime { report.header.movingSeconds = nil }
            let point = CLLocation(coordinate: .init(latitude: sqlite3_column_double(row, 1), longitude: sqlite3_column_double(row, 2)),
                                   altitude: sqlite3_column_double(row, 3), horizontalAccuracy: sqlite3_column_double(row, 4),
                                   verticalAccuracy: sqlite3_column_double(row, 5),
                                   timestamp: Date(timeIntervalSince1970: sqlite3_column_double(row, 6)))
            if let previous, hasTime, previous.timestamp.timeIntervalSince1970 != 0 {
                let gap = point.timestamp.timeIntervalSince(previous.timestamp)
                report.maxGap = max(report.maxGap, gap)
                if gap >= 30 { report.gaps += 1 }
            }
            HikingTrackMetrics.accumulate(point, previous: previous, metrics: &metrics, header: &report.header)
            points += 1
            previous = point
        }
        if let moving = report.header.movingSeconds { report.header.movingSeconds = min(moving, Double(record.seconds)) }
        try query("SELECT reason, SUM(count) FROM hike_filter_summary WHERE hike=? GROUP BY reason", [.text(record.id)]) {
            report.counts[Self.text($0, 0)] = Int(sqlite3_column_int64($0, 1))
        }
        let state = try syncActivityState(recordID: record.id)
        report.canApply = state == nil && !imported && points > 1 && points == record.pointCount
        return report
    }

    func applyAudit(_ preview: TrackAudit, to record: HikingSavedRecord) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let current = try audit(record)
            let h = current.header
            guard current.canApply, h.distance == preview.header.distance, h.ascent == preview.header.ascent,
                  h.descent == preview.header.descent, h.movingSeconds == preview.header.movingSeconds else {
                throw TrackStoreError(message: L10n.ui("活动已变化，请重新计算。"))
            }
            try execute("""
                INSERT INTO hike_stats_history(hike,updated_at,version,distance,moving_s,ascent,descent)
                SELECT id,?,stats_version,distance,moving_s,ascent,descent FROM hike WHERE id=?
                AND (distance!=? OR moving_s IS NOT ? OR ascent!=? OR descent!=? OR stats_version!=?)
                """, [.number(Date().timeIntervalSince1970), .text(record.id), .number(h.distance),
                      h.movingSeconds.map(Value.number) ?? .null, .number(h.ascent), .number(h.descent), .text(h.statsVersion)])
            try execute("UPDATE hike SET distance=?, moving_s=?, ascent=?, descent=?, stats_version=? WHERE id=?",
                        [.number(h.distance), h.movingSeconds.map(Value.number) ?? .null, .number(h.ascent),
                         .number(h.descent), .text(h.statsVersion), .text(record.id)])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
