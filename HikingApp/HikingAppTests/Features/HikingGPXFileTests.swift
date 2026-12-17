import XCTest
import zlib
@testable import HikingApp

nonisolated final class HikingGPXFileTests: XCTestCase {
    private let sample = """
    <gpx xmlns="http://www.topografix.com/GPX/1/1" xmlns:x="urn:unknown">
      <wpt lat="32" lon="119"><name>松 &amp; 石</name><desc><![CDATA[林<道>]]></desc></wpt>
      <wpt lat="32.2" lon="119.1"/>
      <trk><name>扬州</name>
        <trkseg>
          <trkpt lat="32" lon="119"><time>2026-12-12T05:57:58Z</time><ele>12.8</ele><speed>3</speed></trkpt>
          <trkpt lat="32.01" lon="119.02"><extensions><x:speed>99</x:speed></extensions></trkpt>
        </trkseg>
        <trkseg><trkpt lat="32.1" lon="119.3"/></trkseg>
      </trk>
      <rte><rtept lat="50" lon="90"/><rtept lat="51" lon="91"/></rte>
    </gpx>
    """

    @MainActor func testRoundTripPreservesSegmentBoundariesAndSelectedWaypoints() async throws {
        let input = try HikingGPXDocument.parse(sample)
        XCTAssertEqual(input.tracks.map(\.points.count), [2,1])
        XCTAssertEqual(input.routes.first?.points.count, 2)
        XCTAssertEqual(input.tracks.first?.name, "扬州")
        XCTAssertEqual(input.segments(in: 1..<3).map(\.points.count), [1,1])
        XCTAssertEqual(input.segments(in: 2..<3).map(\.points.count), [1])
        XCTAssertNil(input.tracks.first?.points.last?.speed)
        let url = try await input.export(name: "测试/<a> & b", selected: [0])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let result = try await HikingGPXFiles.open(url)
        XCTAssertEqual(result.document.markers.count, 1)
        XCTAssertEqual(result.document.markers.first?.name, "松 & 石")
        XCTAssertEqual(result.document.markers.first?.note, "林<道>")
        XCTAssertEqual(result.document.tracks.map(\.points.count), [2,1])
        XCTAssertEqual(result.document.tracks.first?.points.first?.date, input.tracks.first?.points.first?.date)
        XCTAssertEqual(result.document.tracks.first?.points.first?.speed, 3)
        XCTAssertEqual(result.document.tracks.first?.points.first?.elevation, 12.8)
        XCTAssertNil(result.document.tracks.last?.points.first?.date)
        let publication = try await HikingPublicationGPX.read(url)
        XCTAssertEqual(publication.markers.count, 1)
        XCTAssertEqual(publication.segments.first?.first, [119, 32])
    }

    func testPublicationSimplifiesOnlyTheMap() async throws {
        let text = "<gpx><trk><trkseg>" + String(repeating: "<trkpt lat=\"1\" lon=\"2\"/>", count: 12_001) + "</trkseg></trk></gpx>"
        XCTAssertEqual(try HikingGPXDocument.parse(text).tracks.first?.points.count, 12_001)
        let publication = try await HikingPublicationGPX.restore(text)
        XCTAssertEqual(publication.text, text)
        XCTAssertLessThanOrEqual(publication.segments[0].count, 12_000)
        XCTAssertThrowsError(try HikingGPXDocument.parse("<!DOCTYPE gpx><gpx/>"))
        XCTAssertThrowsError(try HikingGPXDocument.parse("<gpx><wpt lat=\"91\" lon=\"3\"/></gpx>"))
    }

    func testPublicationPointBoundary() async throws {
        let point = "<trkpt lat=\"1\" lon=\"2\"/>"
        let start = "<gpx><trk><trkseg>" + String(repeating: point, count: 499_999)
        let end = "<trkpt lat=\"1\" lon=\"3\"/></trkseg></trk></gpx>"
        let publication = try await HikingPublicationGPX.restore(start + end)
        XCTAssertEqual(publication.segments.first?.first, [2, 1])
        XCTAssertEqual(publication.segments.first?.last, [3, 1])
        XCTAssertLessThanOrEqual(publication.segments[0].count, 12_000)
        XCTAssertThrowsError(try HikingGPXDocument.parse(start + point + end))
    }

    func testOriginalDeduplicationRenameAndRemoval() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "例子.gpx")
        try Data(sample.utf8).write(to: url)
        let files = HikingGPXFiles(folder: folder.appending(path: "library"))
        let source = try await HikingGPXFiles.open(url)
        let original = try files.save(source, system: .wgs84)
        let copy = try await HikingGPXFiles.open(url)
        XCTAssertEqual(try files.save(copy, system: .wgs84).id, original.id)
        try files.rename(original, to: "新名字")
        XCTAssertEqual(try files.list().map(\.name), ["新名字"])
        XCTAssertEqual(try Data(contentsOf: files.original(original)), Data(sample.utf8))
        try files.remove(original)
        XCTAssertTrue(try files.list().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor func testContinuationRetainsOriginalTimesSeparatelyFromSortOrder() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HikingTrackStore(directory: folder)
        let source = try HikingGPXDocument.parse(sample)
        var header = try store.createGPXContinuation(source)
        XCTAssertThrowsError(try store.createGPXContinuation(source))
        XCTAssertEqual(try store.segments(for: header.id).map(\.count), [2,1])
        XCTAssertEqual(try store.waypoints(for: header.id).count, 2)
        XCTAssertEqual(header.movingSeconds, 0)
        XCTAssertEqual(header.distance, 0)
        header.endedAt = Date()
        try store.save(header)
        let record = try XCTUnwrap(store.records().first)
        let restored = try store.gpxDocument(for: record)
        XCTAssertEqual(restored.tracks.first?.points.first?.date, source.tracks.first?.points.first?.date)
        XCTAssertNil(restored.tracks.first?.points.last?.date)
        XCTAssertEqual(restored.tracks.first?.points.first?.speed, 3)
    }

    @MainActor func testHistoryIsAtomicPrivateAndIdempotent() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HikingTrackStore(directory: dir)
        let url = dir.appending(path: "history.gpx")
        try sample.replacingOccurrences(of: "<extensions>", with: "<time>2026-12-12T06:57:58Z</time><ele>32.8</ele><extensions>")
            .write(to: url, atomically: true, encoding: .utf8)
        var source = try await HikingGPXFiles.open(url)
        XCTAssertFalse(source.entry.automaticHistory)
        source.entry.workoutID = UUID()
        source.entry.name = "步行 · 2026年12月12日"
        XCTAssertTrue(source.entry.automaticHistory)
        source.entry.importAsHistory = false
        XCTAssertFalse(source.entry.automaticHistory)
        source.entry.importAsHistory = true
        store.setCloudVisibility(owner: 42)
        for _ in 0..<2 { try await HikingHistoryImport.save(source, in: dir, owner: 42) }
        XCTAssertEqual(try store.records().count, 1)
        let record = try XCTUnwrap(store.records().first)
        XCTAssertEqual(record.seconds, 3600)
        XCTAssertEqual(record.ascentMeters, 20, accuracy: 0.01)
        XCTAssertEqual(record.distanceMeters, try XCTUnwrap(source.entry.summary).distance, accuracy: 0.01)
        XCTAssertEqual(record.pointCount, 3)
        XCTAssertEqual(try store.waypoints(for: record.id).count, 2)
        XCTAssertTrue(try store.remainingImports([source.entry]).isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.syncActivityState(recordID: record.id)).isPending)
        let output = dir.appending(path: "history.gz")
        _ = try store.backupSources(recordID: record.id, trackURL: output)
        let stream = try XCTUnwrap(gzopen(output.path, "rb"))
        defer { gzclose(stream) }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = bytes.withUnsafeMutableBytes { gzread(stream, $0.baseAddress, UInt32($0.count)) }
        XCTAssertGreaterThan(n, 0)
        let payload = try JSONSerialization.jsonObject(with: Data(bytes.prefix(max(0, Int(n))))) as? [String: Any]
        XCTAssertEqual(payload?["source"] as? String, "gpx_import")
        let segments = try XCTUnwrap(payload?["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.compactMap { ($0["points"] as? [[String: Any]])?.count }, [2, 1])
        let points = try XCTUnwrap(segments.first?["points"] as? [[String: Any]])
        XCTAssertEqual(points.first?["time"] as? String, "2026-12-12T05:57:58.000Z")
        let year = HikingYear(year: 2026, count: 0, activityIds: [], months: Array(repeating: 0, count: 12), ascent: 0, seconds: 0)
        XCTAssertEqual(year.includingImports([record]).count, 1)
        var synced = year
        synced.activityIds = [try XCTUnwrap(UUID(uuidString: record.id))]
        XCTAssertEqual(synced.includingImports([record]).count, 0)
        store.setCloudVisibility(owner: 43)
        XCTAssertTrue(try store.records().isEmpty)
        store.setCloudVisibility(owner: 42)
        try store.delete(record.id)
        try await HikingHistoryImport.save(source, in: dir, owner: 42)
        XCTAssertTrue(try store.records().isEmpty)
    }
}
