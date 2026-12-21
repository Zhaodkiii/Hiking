import XCTest
import UniformTypeIdentifiers
@testable import HikingApp

nonisolated final class HikingImportTests: XCTestCase {
    private let sample = """
    <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
      <Document><Placemark><name>金顶 &amp; 石鼓寺</name><Point><coordinates>114,27</coordinates></Point></Placemark>
      <Placemark><MultiGeometry>
        <LineString><coordinates>114,27,900 114.001,27,923</coordinates></LineString>
        <gx:Track><when>2026-12-15T01:00:00Z</when><when>2026-12-15T01:00:01.123Z</when>
        <gx:coord>116 28 1500</gx:coord><gx:coord>116 28.001 1505</gx:coord></gx:Track>
      </MultiGeometry></Placemark></Document>
    </kml>
    """

    func testKMLKeepsGapsAndMetadata() throws {
        let doc = try HikingKML.parse(Data(sample.utf8))
        XCTAssertEqual(doc.tracks.map(\.points.count), [2,2])
        XCTAssertNotNil(doc.tracks.last?.points.last?.date)
        XCTAssertEqual(doc.markers.first?.name, "金顶 & 石鼓寺")
        let summary = ImportSummary(doc, origin: "KML")
        XCTAssertEqual(summary.ascent, 28)
        XCTAssertTrue((200...220).contains(summary.distance))
        XCTAssertEqual(summary.samples.count, 2)
    }

    func testBrokenDocuments() {
        for input in ["<kml/>", "<!DOCTYPE kml><kml/>", "<kml><LineString><coordinates>200,91 0,0</coordinates></LineString></kml>",
                      "<kml><Point><coordinates>1,2</coordinates></Point></kml>"] {
            XCTAssertThrowsError(try HikingKML.parse(Data(input.utf8)))
        }
        XCTAssertThrowsError(try HikingKMZ.mainDocument(Data(repeating: 0, count: 120)))
    }

    func testArchiveAndCRC() throws {
        let zip = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIABY+j10/kNmANQAAAEwAAAAHAAAAZG9jLmttbLPJzs2xs/HJzEsNLinKzEu3s0nOzy9KycxLLEkttjM0NNExMlcAUxY2+shSNvrImvRBxgAAUEsBAhQDFAAAAAgAFj6PXT+Q2YA1AAAATAAAAAcAAAAAAAAAAAAAAIABAAAAAGRvYy5rbWxQSwUGAAAAAAEAAQA1AAAAWgAAAAAA"))
        let doc = try HikingKML.parse(HikingKMZ.mainDocument(zip))
        XCTAssertEqual(doc.tracks[0].points.count, 2)
        XCTAssertNil(ImportSummary(doc, origin: "KMZ").ascent)
        var damaged = zip
        damaged[40] ^= 1
        XCTAssertThrowsError(try HikingKMZ.mainDocument(damaged))
        XCTAssertThrowsError(try HikingKMZ.mainDocument(zip.prefix(45)))
    }

    func testBatchAndWorkoutDeduplication() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = HikingGPXFiles(folder: root)
        let doc = try HikingKML.parse(Data(sample.utf8))
        var first = try await HikingGPXFiles.converted(doc, name: "训练", origin: "健康")
        first.entry.workoutID = UUID()
        var second = try await HikingGPXFiles.converted(doc, name: "同一训练", origin: "健康")
        second.entry.workoutID = first.entry.workoutID
        XCTAssertNotEqual(first.entry.digest, second.entry.digest)
        let another = try await HikingGPXFiles.converted(doc, name: "另一条", origin: "KML")
        let entries = try await library.storeImports([first, second, another])
        XCTAssertEqual(entries[0].id, entries[1].id)
        XCTAssertNotEqual(entries[0].id, entries[2].id)
        XCTAssertEqual(try library.list().count, 2)
        XCTAssertEqual(try library.list().first(where: { $0.id == first.id })?.workoutID, first.entry.workoutID)
        try Data("changed".utf8).write(to: library.original(entries[0]))
        do {
            _ = try await HikingGPXFiles.open(library.original(entries[0]), entry: entries[0])
            XCTFail("不应打开损坏的文件")
        } catch HikingGPXDocument.SourceError.invalid {}
    }

    func testFileTypesAndStorage() async throws {
        for ext in ["gpx","kml","kmz"] { XCTAssertNotNil(UTType(filenameExtension: ext)) }
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appending(path: "金顶.KML")
        try Data(sample.utf8).write(to: input)
        let source = try await HikingGPXFiles.imported(input)
        let library = HikingGPXFiles(folder: root.appending(path: "a"))
        let entries = try await library.storeImports([source,source])
        XCTAssertEqual(entries[0].id, entries[1].id)
        XCTAssertTrue(try HikingGPXFiles(folder: root.appending(path: "b")).list().isEmpty)
        XCTAssertEqual(try library.list().count, 1)
        try library.rename(entries[0], to: "金顶环线")
        let entry = try XCTUnwrap(library.list().first)
        XCTAssertEqual(entry.name, "金顶环线")
        XCTAssertEqual(entry.summary?.origin, "KML")
        let copy = try await HikingGPXFiles.open(library.original(entry), entry: entry)
        XCTAssertEqual(copy.document.tracks.count, 2)
        XCTAssertEqual(copy.document.markers.first?.name, "金顶 & 石鼓寺")
        try library.remove(entry)
        XCTAssertTrue(try library.list().isEmpty)
    }
}

extension HikingImportTests {
    func testReviewRejectsZeroDistanceAndAcceptsMissingElevation() async throws {
        let empty = HikingGPXDocument(tracks: [.init(points: [.init(lat: 31, lon: 117), .init(lat: 31, lon: 117)])])
        var doc = empty
        doc.tracks[0].points[1].lon += 0.01
        var source = try await HikingGPXFiles.converted(doc, name: "无海拔", origin: "GPX")
        XCTAssertNil(source.entry.summary?.ascent)
        XCTAssertTrue(try HikingGPXFiles.validateImport(source, pending: [], known: []))
        XCTAssertFalse(try HikingGPXFiles.validateImport(source, pending: [source], known: []))
        XCTAssertFalse(try HikingGPXFiles.validateImport(source, pending: [], known: [source.entry]))
        source.entry.summary = ImportSummary(empty, origin: "GPX")
        XCTAssertThrowsError(try HikingGPXFiles.validateImport(source, pending: [], known: []))
    }

    func testPartialCommitAndRetry() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = HikingGPXFiles(folder: root)
        let doc = try HikingKML.parse(Data(sample.utf8))
        var first = try await HikingGPXFiles.converted(doc, name: "山脊", origin: "KML")
        first.entry.name = HikingGPXFiles.safeName("改名/后")
        let second = try await HikingGPXFiles.converted(doc, name: "山谷", origin: "KML")
        let existing = try library.save(first, system: .wgs84)
        var conflict = second
        conflict.entry = .init(id: existing.id, name: "冲突", digest: second.entry.digest,
            bytes: second.bytes.count, date: .now, system: .wgs84, summary: second.entry.summary)
        let third = try await HikingGPXFiles.converted(doc, name: "山顶", origin: "KML")
        let result = await library.commitImport([conflict, third])
        XCTAssertEqual(result.saved.map(\.id), [third.id])
        XCTAssertEqual(result.retry.map(\.id), [existing.id])
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(try library.list().first { $0.id == existing.id }?.name, "改名-后")
        let retry = await library.commitImport([second])
        XCTAssertEqual(retry.saved.count, 1)
        XCTAssertEqual(try library.list().count, 3)
    }
}

extension HikingImportTests {
    func testActivityRouteKeepsLinkAndStripsSensitiveMetadata() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = HikingGPXFiles(folder: folder)
        let doc = try HikingKML.parse(Data(sample.utf8))
        let id = UUID().uuidString
        let source = try await HikingGPXFiles.activitySource(doc, name: "环线", id: id)
        XCTAssertEqual(source.document.tracks.map(\.points.count), [2, 2])
        XCTAssertTrue(source.document.markers.isEmpty)
        XCTAssertTrue(source.document.tracks.flatMap(\.points).allSatisfy { $0.date == nil && $0.speed == nil })
        XCTAssertEqual(source.document.tracks.first?.points.first?.elevation, 900)
        let first = try files.save(source, system: .wgs84)
        try files.rename(first, to: "已改名")
        let again = try await HikingGPXFiles.activitySource(doc, name: "另一个名称", id: id)
        XCTAssertEqual(try files.save(again, system: .wgs84).id, first.id)
        let items = try files.list()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.sourceActivityID, id)
        XCTAssertEqual(items.first?.name, "已改名")
        var query = HikingLibraryQuery()
        query.source = .activities
        XCTAssertEqual(query.results(items, search: "").count, 1)
        query.source = .files
        XCTAssertTrue(query.results(items, search: "").isEmpty)
        XCTAssertNotEqual(HikingGPXFiles.library(owner: nil).folder, HikingGPXFiles.library(owner: 42).folder)
    }

    func testLibraryFilterAndOrder() {
        func entry(_ name: String, _ length: Double, _ time: Double, health: Bool = false) -> HikingGPXFiles.Entry {
            let doc = HikingGPXDocument(tracks: [.init(points: [.init(lat: 30, lon: 115), .init(lat: 30, lon: 115 + length)])])
            return .init(id: UUID(), name: name, digest: name, bytes: 20, date: Date(timeIntervalSince1970: time),
                         system: .wgs84, summary: ImportSummary(doc, origin: health ? "健康" : "GPX"),
                         workoutID: health ? UUID() : nil)
        }
        let items = [entry("金顶", 0.2, 1), entry("西湖", 0.1, 3, health: true), entry("金顶环线", 0.3, 2)]
        var query = HikingLibraryQuery()
        XCTAssertEqual(query.results(items, search: "").map(\.name), ["西湖", "金顶环线", "金顶"])
        var marked = items
        marked[2].starred = true
        query.source = .starred
        XCTAssertEqual(query.results(marked, search: "").map(\.name), ["金顶环线"])
        query.source = .files
        query.order = .name
        XCTAssertEqual(query.results(items, search: "").map(\.name), ["金顶", "金顶环线"])
        query.order = .longest
        XCTAssertEqual(query.results(items, search: " 金顶 ").map(\.name), ["金顶环线", "金顶"])
        query.order = .shortest
        XCTAssertEqual(query.results(items, search: "").map(\.name), ["金顶", "金顶环线"])
        query.source = .health
        XCTAssertTrue(query.results(items, search: "金顶").isEmpty)
        XCTAssertEqual(query.results(items, search: "").map(\.name), ["西湖"])
    }
}

extension HikingImportTests {
    @MainActor func testHealthDetailUsesWorkoutForEntireRouteAndGeometryForSelection() {
        var geometry = ImportSummary(distance: 222, ascent: 5, lines: [])
        geometry.gapCount = 1
        var health = ImportSummary(distance: 896, ascent: 14, lines: [])
        health.workoutDuration = 2849
        var entry = HikingGPXFiles.Entry(id: UUID(), name: "徒步", digest: "test", bytes: 0, date: Date(),
                                         system: .wgs84, summary: health, workoutID: UUID())
        let whole = HikingLibraryIndex.displaySummary(entry: entry, geometry: geometry, wholeTrack: true)
        XCTAssertEqual(whole.distance, 896)
        XCTAssertEqual(whole.ascent, 14)
        XCTAssertEqual(whole.workoutDuration, 2849)
        XCTAssertEqual(whole.gapCount, 1)
        let selected = HikingLibraryIndex.displaySummary(entry: entry, geometry: geometry, wholeTrack: false)
        XCTAssertEqual(selected.distance, 222)
        XCTAssertNil(selected.workoutDuration)
        entry.workoutID = nil
        XCTAssertEqual(HikingLibraryIndex.displaySummary(entry: entry, geometry: geometry, wholeTrack: true).distance, 222)
    }

    @MainActor func testActivityRouteUsesSavedTotalsWithoutReconstructingPrivateTimestamps() throws {
        let id = UUID().uuidString
        let entry = HikingGPXFiles.Entry(id: UUID(), name: "徒步", digest: "test", bytes: 0, date: Date(),
                                         system: .wgs84, summary: .init(distance: 914, ascent: 61, lines: []),
                                         sourceActivityID: id.lowercased())
        let record = HikingSavedRecord(id: id, activity: "徒步", startedAt: Date(), endedAt: Date(),
                                       seconds: 2849, distanceMeters: 902, ascentMeters: 37,
                                       descentMeters: 38, pointCount: 132, hasElevation: true)
        let resolved = try XCTUnwrap(HikingLibraryIndex.applyingActivityTotals([entry], records: [record]).first)
        XCTAssertEqual(resolved.summary?.distance, 902)
        XCTAssertEqual(resolved.summary?.ascent, 37)
        XCTAssertNil(resolved.summary?.workoutStart)
        XCTAssertNil(resolved.summary?.workoutEnd)
    }
}
