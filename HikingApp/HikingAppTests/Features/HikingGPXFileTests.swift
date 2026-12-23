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
        try HikingTrackStore.exportTrack(directory: store.directory, activityID: XCTUnwrap(UUID(uuidString: record.id)), recordID: record.id, to: output)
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

extension HikingGPXFileTests {
    @MainActor func testWorkoutTotalsSurviveLibraryAndHistoryImport() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HikingTrackStore(directory: dir)
        let library = HikingGPXFiles(folder: dir.appending(path: "library"))
        let url = dir.appending(path: "workout.gpx")
        try sample.write(to: url, atomically: true, encoding: .utf8)
        var source = try await HikingGPXFiles.open(url)
        let start = try XCTUnwrap(source.document.tracks.first?.points.first?.date)
        source.entry.workoutID = UUID()
        source.entry.summary?.distance = 8180
        source.entry.summary?.ascent = 609
        source.entry.summary?.workoutStart = start
        source.entry.summary?.workoutEnd = start.addingTimeInterval(12508)
        source.entry.summary?.workoutDuration = 12507
        _ = try library.save(source, system: .wgs84)
        let item = try XCTUnwrap(library.list().first)
        let reopened = try await HikingGPXFiles.open(library.original(item), entry: item)
        try await HikingHistoryImport.save(reopened, in: dir, owner: nil)
        let record = try XCTUnwrap(store.records().first)
        XCTAssertEqual(record.distanceMeters, 8180)
        XCTAssertEqual(record.ascentMeters, 609)
        XCTAssertEqual(record.seconds, 12507)
        XCTAssertEqual(record.endedAt.timeIntervalSince(record.startedAt), 12508)
        XCTAssertEqual(record.statsVersion, "healthkit")
    }

    func testDenseGPXDoesNotCountUnobservedGapOrBridgeSparseRoutes() async throws {
        var doc = HikingGPXDocument()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0...40).map { index -> HikingGPXPoint in
            let offset = Double(index + (index >= 30 ? 100 : 0))
            let date = start.addingTimeInterval(Double(index + (index >= 30 ? 60 : 0)))
            return .init(lat: 0, lon: offset / 111_319.49, date: date, elevation: 100 + Double(index) / 10)
        }
        doc.tracks = [.init(points: points)]
        let summary = ImportSummary(doc, origin: "GPX")
        XCTAssertEqual(summary.distance, 39, accuracy: 0.1)
        XCTAssertEqual(summary.ascent ?? 0, 4, accuracy: 0.01)
        let clean = try doc.optimizedRecording()
        let url = try await clean.export(name: "定位中断", selected: [])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let reopened = try await HikingGPXFiles.open(url)
        XCTAssertEqual(reopened.document.tracks.map(\.points.count), [30, 11])
        XCTAssertEqual(reopened.entry.summary?.ascent ?? 0, 4, accuracy: 0.01)
        XCTAssertEqual(reopened.entry.summary?.distance ?? 0, 39, accuracy: 0.1)
        doc.tracks[0].points = points.map { var point = $0; point.date = nil; return point }
        XCTAssertEqual(ImportSummary(doc, origin: "GPX").distance, 140, accuracy: 0.1)
    }
}

extension HikingGPXFileTests {
    func testOptimizedExportRemovesOnlyConfirmedDriftAndKeepsSegmentTimes() async throws {
        var doc = HikingGPXDocument()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func point(_ t: Double, _ offset: Double) -> HikingGPXPoint {
            .init(lat: 0, lon: offset / 111_319.49, date: start.addingTimeInterval(t), elevation: 110, speed: 1.25)
        }
        doc.tracks = [.init(points: [point(0, 0), point(1, 32), point(2, 30), point(3, 3), point(4, 4),
                                      point(150, 170), point(151, 171)])]
        let clean = try doc.optimizedRecording()
        XCTAssertEqual(doc.tracks[0].points.count, 7)
        XCTAssertEqual(clean.tracks.map(\.points.count), [3, 2])
        let file = try await clean.export(name: "徒步", selected: [])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let reopened = try await HikingGPXFiles.open(file)
        XCTAssertEqual(reopened.document.tracks.map(\.points.count), [3, 2])
        XCTAssertEqual(reopened.document.tracks[0].points[1].date, start.addingTimeInterval(3))
        XCTAssertEqual(reopened.document.tracks[0].points[1].speed, 1.25)
        XCTAssertEqual(reopened.entry.summary?.distance ?? 0, 5, accuracy: 0.01)
    }
}

extension HikingGPXFileTests {
    @MainActor func testLegacyHealthPreviewSplitsOutageWithoutChangingWorkoutOrOriginal() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HikingTrackStore(directory: dir)
        let files = HikingGPXFiles(folder: dir.appending(path: "library"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<276).map { i -> HikingGPXPoint in
            let offset = Double(i + (i >= 32 ? 160 : 0))
            let time = start.addingTimeInterval(Double(i + (i >= 32 ? 2447 : 0)))
            return .init(lat: 0, lon: offset / 111_319.49, date: time, elevation: 20)
        }
        let raw = HikingGPXDocument(tracks: [.init(points: points)])
        let file = try await raw.export(name: "徒步", selected: [])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var source = try await HikingGPXFiles.open(file)
        source.entry.workoutID = UUID()
        var old = ImportSummary(raw, origin: "健康")
        old.processingVersion = nil
        old.gapCount = nil
        old.workoutStart = start
        old.workoutEnd = start.addingTimeInterval(2849)
        old.workoutDuration = 2849
        old.distance = 896
        old.ascent = 14
        source.entry.summary = old
        _ = try files.save(source, system: .wgs84)
        let migrated = try await files.refreshedEntries()
        let item = try XCTUnwrap(migrated.first)
        XCTAssertEqual(item.summary?.gapCount, 1)
        XCTAssertEqual(item.summary?.samples.count, 2)
        XCTAssertEqual(item.summary?.distance, 896)
        XCTAssertEqual(item.summary?.ascent, 14)
        XCTAssertEqual(try files.list().first?.summary?.gapCount, 1)
        XCTAssertEqual(try Data(contentsOf: files.original(item)), source.bytes)
        let opened = try await HikingGPXFiles.open(files.original(item), entry: item)
        XCTAssertEqual(opened.document.tracks.map(\.points.count), [32, 244])
        let geometry = ImportSummary(opened.document, origin: "GPX")
        XCTAssertEqual(geometry.distance, 274, accuracy: 0.1)
        let detail = HikingLibraryIndex.displaySummary(entry: item, geometry: geometry, wholeTrack: true)
        XCTAssertEqual(detail.distance, 896)
        XCTAssertEqual(detail.ascent, 14)
        XCTAssertEqual(detail.workoutDuration, 2849)
        try await HikingHistoryImport.save(opened, in: dir, owner: nil)
        let record = try XCTUnwrap(store.records().first)
        XCTAssertEqual(record.distanceMeters, detail.distance)
        XCTAssertEqual(record.seconds, 2849)
        XCTAssertEqual(try store.segments(for: record.id).map(\.count), [32, 244])
        XCTAssertEqual(try store.mapSamples(for: record.id).last?.first?.segmentReason, "signal_recovered")
        let exported = try store.gpxDocument(for: record)
        XCTAssertTrue(exported.tracks.last?.startsAfterGap == true)
    }

    @MainActor func testPrecisionSurvivesGPXHistoryAndReExport() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HikingTrackStore(directory: dir)
        let points = (0..<10).map { i -> HikingGPXPoint in
            let time = Date(timeIntervalSince1970: 1_800_000_000 + Double(i))
            let altitude: Double = i == 4 ? 145 : 20
            let accuracy: Double = i == 4 ? 45 : 2
            return HikingGPXPoint(lat: 0, lon: Double(i) / 111_319.49, date: time,
                                  elevation: altitude, speed: 1, horizontalAccuracy: 4.25, verticalAccuracy: accuracy)
        }
        let doc = HikingGPXDocument(tracks: [.init(points: points)])
        let url = try await doc.export(name: "accuracy", selected: [])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = try await HikingGPXFiles.open(url)
        XCTAssertEqual(source.entry.summary?.ascent, 0)
        XCTAssertEqual(source.document.warnings, 0)
        try await HikingHistoryImport.save(source, in: dir, owner: nil)
        let record = try XCTUnwrap(store.records().first)
        let reread = try store.gpxDocument(for: record)
        let p = try XCTUnwrap(reread.tracks.first?.points[4])
        XCTAssertEqual(p.horizontalAccuracy, 4.25)
        XCTAssertEqual(p.verticalAccuracy, 45)
        XCTAssertEqual(p.speed, 1)
        XCTAssertEqual(p.elevation, 145)
        XCTAssertNil(p.validElevation)
        XCTAssertEqual(try store.elevationProfile(for: record.id).samples.count, 9)
        let bad = "<gpx xmlns:h=\"https://hiking.local/gpx/1\"><trk><trkseg><trkpt lat=\"1\" lon=\"2\"><extensions><h:horizontalAccuracy>-1</h:horizontalAccuracy><h:verticalAccuracy>nan</h:verticalAccuracy></extensions></trkpt></trkseg></trk></gpx>"
        let rejected = try HikingGPXDocument.parse(bad)
        XCTAssertEqual(rejected.warnings, 2)
        XCTAssertNil(rejected.tracks.first?.points.first?.verticalAccuracy)
    }
}

extension HikingGPXFileTests {
    func testMissingTimestampCannotHideIndependentSignalLoss() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let times: [Double?] = [0, nil, 2, 1000, 1001]
        let points = times.enumerated().map { index, offset in
            HikingGPXPoint(lat: 31, lon: 117 + Double(index) / 10_000, date: offset.map { start.addingTimeInterval($0) })
        }
        let doc = try HikingGPXDocument(tracks: [.init(points: points)]).processedRecording()
        XCTAssertEqual(doc.tracks.map(\.points.count), [3, 2])
        XCTAssertNil(doc.tracks.first?.points[1].date)
        XCTAssertEqual(ImportSummary(doc, origin: "GPX").gapCount, 1)
    }
}
