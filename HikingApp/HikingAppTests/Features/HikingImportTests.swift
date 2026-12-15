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
