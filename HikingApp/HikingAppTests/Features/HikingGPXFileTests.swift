import XCTest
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

    func testPersonalLimitsAreSeparateFromPublication() async throws {
        let text = "<gpx><trk><trkseg>" + String(repeating: "<trkpt lat=\"1\" lon=\"2\"/>", count: 12_001) + "</trkseg></trk></gpx>"
        XCTAssertEqual(try HikingGPXDocument.parse(text).tracks.first?.points.count, 12_001)
        do {
            _ = try await HikingPublicationGPX.restore(text)
            XCTFail("Publication should reject more than 12,000 points")
        } catch HikingGPXDocument.SourceError.tooManyPoints {}
        XCTAssertThrowsError(try HikingGPXDocument.parse("<!DOCTYPE gpx><gpx/>"))
        XCTAssertThrowsError(try HikingGPXDocument.parse("<gpx><wpt lat=\"91\" lon=\"3\"/></gpx>"))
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
}
