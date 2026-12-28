import SwiftUI

extension HikingGPXDocument {
    func segments(in range: Range<Int>) -> [HikingGPXSegment] {
        var start = 0
        return tracks.compactMap { line in
            let end = start + line.points.count
            defer { start = end }
            let retained = (start..<end).clamped(to: range)
            guard !retained.isEmpty else { return nil }
            var clipped = line
            clipped.points = Array(line.points[(retained.lowerBound - start)..<(retained.upperBound - start)])
            return clipped
        }
    }

    @concurrent func export(name: String, selected: Set<Int>) async throws -> URL {
        guard tracks.contains(where: { !$0.points.isEmpty }) || markers.indices.contains(where: selected.contains)
        else { throw SourceError.noData }
        let folder = FileManager.default.temporaryDirectory.appending(path: "GPX-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        let url = folder.appending(path: HikingGPXFiles.safeName(name) + ".gpx")
        do {
            try Data().write(to: url, options: .completeFileProtection)
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var bytes = Data()
            func append(_ text: String) throws {
                try Task.checkCancellation()
                bytes.append(contentsOf: text.utf8)
                if bytes.count >= 64 * 1024 {
                    try output.write(contentsOf: bytes)
                    bytes.removeAll(keepingCapacity: true)
                }
            }
            func escape(_ text: String) -> String {
                let valid = text.unicodeScalars.filter { (9...10).contains($0.value) || $0.value == 13 ||
                    ($0.value >= 32 && $0.value != 0xffff && $0.value != 0xfffe) }
                return String(valid).replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            func decimal(_ number: Double) -> String {
                let text = String(number)
                return text.contains("e") ? String(format: "%.10f", number) : text
            }
            func emit(_ p: HikingGPXPoint, tag: String) throws {
                let lat = String(format: "%.10f", p.lat)
                let lon = String(format: "%.10f", p.lon)
                var xml = "<\(tag) lat=\"\(lat)\" lon=\"\(lon)\">"
                if let h = p.elevation, h.isFinite { xml += "<ele>\(decimal(h))</ele>" }
                if let time = p.date { xml += "<time>\(format.string(from: time))</time>" }
                if !p.name.isEmpty { xml += "<name>\(escape(p.name))</name>" }
                if !p.note.isEmpty { xml += "<desc>\(escape(p.note))</desc>" }
                var extensions = ""
                if let speed = p.speed, speed.isFinite, speed >= 0 {
                    extensions += "<gpxtpx:TrackPointExtension><gpxtpx:speed>\(decimal(speed))</gpxtpx:speed></gpxtpx:TrackPointExtension>"
                }
                if let h = p.horizontalAccuracy, h.isFinite, h >= 0 {
                    extensions += "<h:horizontalAccuracy>\(decimal(h))</h:horizontalAccuracy>"
                }
                if let v = p.verticalAccuracy, v.isFinite, v >= 0 {
                    extensions += "<h:verticalAccuracy>\(decimal(v))</h:verticalAccuracy>"
                }
                if !extensions.isEmpty {
                    xml += "<extensions>\(extensions)</extensions>"
                }
                try append(xml + "</\(tag)>\n")
            }
            try append("""
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="Hiking" xmlns="http://www.topografix.com/GPX/1/1" xmlns:h="https://hiking.local/gpx/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v2">
                <metadata><name>\(escape(name))</name></metadata>

                """)
            for i in markers.indices where selected.contains(i) { try emit(markers[i], tag: "wpt") }
            if !tracks.isEmpty {
                try append("<trk><name>\(escape(name))</name>\n")
                for segment in tracks where !segment.points.isEmpty {
                    try append("<trkseg>\n")
                    for point in segment.points { try emit(point, tag: "trkpt") }
                    if segment.continuesElevation || segment.startsAfterGap {
                        try append("<extensions>")
                        if segment.continuesElevation { try append("<h:continuesElevation>true</h:continuesElevation>") }
                        if segment.startsAfterGap { try append("<h:signalGap>true</h:signalGap>") }
                        try append("</extensions>\n")
                    }
                    try append("</trkseg>\n")
                }
                try append("</trk>\n")
            }
            try append("</gpx>")
            try output.write(contentsOf: bytes)
            try output.close()
            guard let parser = XMLParser(contentsOf: url), parser.parse() else { throw SourceError.invalid }
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

private struct HikingGPXShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct HikingGPXExport: View {
    let name: String
    let document: HikingGPXDocument
    var optimized: HikingGPXDocument? = nil
    @State private var useOptimized = true
    private var output: HikingGPXDocument { useOptimized ? optimized ?? document : document }
    @State private var selected = Set<Int>()
    @State private var url: URL?
    @State private var sharing = false
    @State private var error: String?
    @State private var exporting = false
    @State private var part = -1

    private var count: Int { output.tracks.reduce(0) { $0 + $1.points.count } }
    // Keep the boundary point in both adjacent files so no traversed edge disappears.
    private var parts: Int { max(1, (count - 1 + 11_998) / 11_999) }
    private func range(for index: Int) -> Range<Int> {
        let lower = index * 11_999
        return lower..<min(count, lower + 12_000)
    }

    var body: some View {
        Form {
            Section(L10n.ui("导出范围")) {
                if optimized != nil {
                    Toggle(L10n.ui("优化轨迹副本"), isOn: $useOptimized)
                        .onChange(of: useOptimized) { part = -1 }
                    Text(L10n.ui("过滤疑似静止漂移和跳点，在定位中断处断开。保留原始活动。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if parts > 1 {
                    Picker(L10n.ui("导出范围"), selection: $part) {
                        Text(L10n.ui("完整轨迹")).tag(-1)
                        ForEach(0..<parts, id: \.self) { i in
                            Text(L10n.ui("第 {1} – {2} 点", "\(range(for: i).lowerBound + 1)", "\(range(for: i).upperBound)")).tag(i)
                        }
                    }
                    Text(L10n.ui("公开发布支持 50 万个轨迹点，地图自动简化。可单独导出分段副本，航点需自行选择。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                LabeledContent(L10n.ui("导出轨迹段"), value: "\(output.tracks.count)")
                LabeledContent(L10n.ui("导出定位点"), value: "\(part < 0 ? count : range(for: part).count)")
                Text(L10n.ui("文件包含原始 WGS84 位置和可用的时间、海拔、速度和定位精度。仅所选航点的坐标、名称和说明会写入文件。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !document.markers.isEmpty {
                Section(L10n.ui("附带航点 · 已选 {1}", "\(selected.count)")) {
                    Button(selected.count == document.markers.count ? L10n.ui("全不选") : L10n.ui("全选")) {
                        selected = selected.count == document.markers.count ? [] : Set(document.markers.indices)
                    }
                    ForEach(document.markers.indices, id: \.self) { index in
                        let title = document.markers[index].name
                        Toggle(title.isEmpty ? L10n.ui("航点 {1}", "\(index + 1)") : title, isOn: Binding(
                            get: { selected.contains(index) },
                            set: { if $0 { selected.insert(index) } else { selected.remove(index) } }
                        ))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Button(L10n.ui("保存到文件或分享"), systemImage: "square.and.arrow.up") { exporting = true }
                .disabled(exporting || (document.tracks.isEmpty && selected.isEmpty))
        }
        .navigationTitle(L10n.ui("导出 GPX"))
        .task(id: exporting) {
            guard exporting else { return }
            defer { exporting = false }
            do {
                var copy = output
                if part >= 0 {
                    copy.tracks = output.segments(in: range(for: part))
                }
                let filename = part >= 0 ? "\(name)-\(part + 1)" : name
                let result = try await copy.export(name: filename, selected: selected)
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: result.deletingLastPathComponent())
                    return
                }
                url = result
                sharing = true
            } catch { self.error = error.localizedDescription }
        }
        .sheet(isPresented: $sharing, onDismiss: {
            if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            url = nil
        }) {
            if let url { HikingGPXShare(url: url) }
        }
    }
}

struct HikingActivityGPXExport: View {
    let session: HikingRecordingSession
    let record: HikingSavedRecord
    @State private var document: HikingGPXDocument?
    @State private var optimized: HikingGPXDocument?
    @State private var error: String?

    @concurrent private static func prepare(_ source: HikingGPXDocument) async throws -> HikingGPXDocument {
        try source.optimizedRecording()
    }

    var body: some View {
        Group {
            if let error { ContentUnavailableView(error, systemImage: "exclamationmark.triangle") }
            else if let document { HikingGPXExport(name: "\(record.activity)-\(record.startedAt.ISO8601Format())", document: document, optimized: optimized) }
            else { ProgressView(L10n.ui("读取活动…")) }
        }
        .task(id: record.id) {
            do {
                guard let store = session.store else { throw HikingGPXDocument.SourceError.unavailable }
                let source = try store.gpxDocument(for: record)
                optimized = try await Self.prepare(source)
                document = source
            } catch { self.error = error.localizedDescription }
        }
    }
}
