#if DEBUG
import XCTest
import SwiftUI
import MapKit
@testable import HikingApp

nonisolated final class HikingDebugImportTests: XCTestCase {
    @MainActor func testReplacementAndRecovery() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let slot = HikingDebugImport(root: root.appending(path: "Debug"))
        let other = try HikingTrackStore(directory: root.appending(path: "Tracks"))
        let file = root.appending(path: "test.gpx")
        let xml = """
        <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
        <wpt lat="22" lon="108"><name>休息</name></wpt>
        <trk><trkseg><trkpt lat="22" lon="108"/><trkpt lat="22.01" lon="108"/></trkseg></trk></gpx>
        """
        try xml.write(to: file, atomically: true, encoding: .utf8)
        try await HikingHistoryImport.save(HikingGPXFiles.open(file).withTestDates(), in: other.directory, owner: nil)
        let original = try XCTUnwrap(other.records().first)
        try await slot.replace(with: file)
        let first = try XCTUnwrap(slot.session?.records.first)
        XCTAssertGreaterThan(first.seconds, 900)
        XCTAssertEqual(slot.session?.waypoints(for: first).first?.title, "休息")
        do { try await slot.replace(with: root.appending(path: "missing.kmz")); XCTFail() } catch {}
        XCTAssertEqual(slot.session?.records.first?.id, first.id)
        try await slot.replace(with: file)
        XCTAssertEqual(slot.session?.records.count, 1)
        XCTAssertNotEqual(slot.session?.records.first?.id, first.id)
        XCTAssertEqual(HikingDebugImport(root: root.appending(path: "Debug")).session?.records.first?.id, slot.session?.records.first?.id)
        try slot.clear()
        XCTAssertNil(slot.session)
        XCTAssertEqual(try other.records().map(\.id), [original.id])
    }

    @MainActor func testImportedCompletionAutoplaysAndCollapsesIntoDetail() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let slot = HikingDebugImport(root: root.appending(path: "Debug"))
        // Exercise the transition with a winding track so both dimensions need to fit.
        let file = root.appending(path: "sai-kung.gpx")
        let points = HikingReplayTests.saiKung.map { lat, lon, altitude in
            #"<trkpt lat="\#(lat)" lon="\#(lon)"><ele>\#(altitude)</ele></trkpt>"#
        }.joined()
        let xml = """
        <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>西贡 · 麦理浩径</name><trkseg>\(points)</trkseg></trk></gpx>
        """
        try xml.write(to: file, atomically: true, encoding: .utf8)
        try await slot.replace(with: file)
        let session = try XCTUnwrap(slot.session)
        let record = try XCTUnwrap(session.records.first)
        let regular = HikingRecordingSession(storeDirectory: root.appending(path: "Tracks"))
        let screen = HikingCompletionFlow(session: regular, record: record, onOpenRecording: {},
                                          onDone: {}, debugImport: slot)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: screen.environment(\.scenePhase, .active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        func findMap(_ view: UIView) -> MKMapView? {
            if let map = view as? MKMapView { return map }
            for child in view.subviews {
                if let map = findMap(child) { return map }
            }
            return nil
        }
        for _ in 0..<40 {
            if let map = findMap(host.view), map.bounds.height > 400 { break }
            try await Task.sleep(for: .milliseconds(125))
        }
        let map = try XCTUnwrap(findMap(host.view))
        XCTAssertGreaterThan(map.bounds.height, 400)
        let initialHeight = map.bounds.height
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(map.bounds.height, initialHeight, accuracy: 1)
        let fullFrame = map.convert(map.bounds, to: window)
        XCTAssertEqual(fullFrame.minY, window.bounds.minY, accuracy: 1)
        XCTAssertEqual(fullFrame.maxY, window.bounds.maxY, accuracy: 1)
        var transitionHeights: [CGFloat] = []
        for _ in 0..<180 {
            try await Task.sleep(for: .milliseconds(100))
            let height = map.bounds.height
            if height < initialHeight - 5 && height > 241 {
                if let last = transitionHeights.last { XCTAssertLessThanOrEqual(height, last + 1) }
                let midpoint = (initialHeight + 236) / 2
                let crossedMiddle = height < midpoint && (transitionHeights.last ?? initialHeight) >= midpoint
                transitionHeights.append(height)
                if transitionHeights.count == 1 || crossedMiddle {
                    let shot = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                    }
                    let attachment = XCTAttachment(image: shot)
                    attachment.name = "Collapse-\(Int(height))"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
            if abs(height - 236) < 1 { break }
        }
        try await Task.sleep(for: .milliseconds(2400))
        let walker = try XCTUnwrap(map.subviews.flatMap(\.subviews).compactMap { $0 as? HikingReplayWalker }.first)
        XCTAssertFalse(walker.isHidden)
        XCTAssertEqual(walker.superview?.isHidden, false)
        XCTAssertTrue(map.bounds.contains(walker.convert(walker.bounds, to: map)))
        XCTAssertGreaterThanOrEqual(transitionHeights.count, 3)
        XCTAssertTrue(map === findMap(host.view))
        XCTAssertEqual(map.bounds.height, 236, accuracy: 1)
        let ink = try XCTUnwrap(map.subviews.compactMap { $0 as? ReplayRouteInk }.first)
        XCTAssertTrue(map.visibleMapRect.contains(ink.extent))
        XCTAssertEqual(ink.progress, 1, accuracy: 0.001)
        XCTAssertEqual(map.camera.pitch, 0, accuracy: 1)
        XCTAssertNil(try session.store?.syncActivityState(recordID: record.id))
    }

    private func sampleKMZ(in root: URL) throws -> URL {
        // Small KMZ with a gx:Track, start marker and embedded photo with a millisecond timestamp.
        let encoded = """
        UEsDBBQAAAAIAPgymF3kqaBXHAEAAB8CAAAHAAAAZG9jLmttbJVRS07DMBS8Ssia5sWm4RO9WKoo+y6yourCckxqNbajxJCs
        uRNCnAiOgZMimiBY4IX1PjPjGRkPugp6XZk2Lfss3DtXpwBd10WltWUlI2E1eAzI3gGNaMhwU3EhNW8ODA3Xkn28vL4/vyGM
        DW6sMo6hsLYplOFOtozE1+eUIkxnCF9AmMhNykK2olG1U9YwPNverlf5aotKl0HbiCx8UJVsoVYiqk0ZAtvtvNKMc9c7aQpZ
        rLnjDIc7GAxmYa609CmeePUoGbm6TOgyIcvYH4TjEOFIgrnGn8kiz03+F6/s07zhwlfdXhpGY5osCF3EN3lM0oSkNL5HGFe/
        Ai6mAK81Pj24CSgNiA/yPfu59V5JQGcIOJmZuh1+nX0CUEsDBBQAAAAIAPgymF0zMwpxPwAAAEQAAAANAAAAZmlsZXMvcGlj
        LnBuZ+sM8HPn5ZLiYmBg4PX0cAkC0owgzMECJLfK8DABKW5PF8eQilvJKT/4GRhZGRnVJR6nAYUZPF39XNY5JTQBAFBLAQIU
        AxQAAAAIAPgymF3kqaBXHAEAAB8CAAAHAAAAAAAAAAAAAACAAQAAAABkb2Mua21sUEsBAhQDFAAAAAgA+DKYXTMzCnE/AAAA
        RAAAAA0AAAAAAAAAAAAAAIABQQEAAGZpbGVzL3BpYy5wbmdQSwUGAAAAAAIAAgBwAAAAqwEAAAAA
        """
        let file = root.appending(path: "example.kmz")
        try XCTUnwrap(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)).write(to: file)
        return file
    }

    @MainActor func testSampleKMZ() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = try sampleKMZ(in: root)
        let slot = HikingDebugImport(root: root)
        try await slot.replace(with: file)
        let session = try XCTUnwrap(slot.session)
        let record = try XCTUnwrap(session.records.first)
        XCTAssertEqual(record.seconds, 120)
        let markers = session.waypoints(for: record)
        XCTAssertEqual(markers.count, 2)
        XCTAssertEqual(markers.first?.title, "起点")
        XCTAssertEqual(markers.last?.createdAt.timeIntervalSince(record.startedAt), 60)
        XCTAssertEqual(markers.compactMap(\.photoURL).filter { FileManager.default.fileExists(atPath: $0.path) }.count, 1)
        XCTAssertTrue(Calendar.current.isDateInToday(record.startedAt))
        XCTAssertNil(try session.store?.syncActivityState(recordID: record.id))
    }
}

private extension HikingGPXFiles.Source {
    func withTestDates() -> Self {
        var doc = document
        doc.tracks[0].points[0].date = Date(timeIntervalSince1970: 1000)
        doc.tracks[0].points[1].date = Date(timeIntervalSince1970: 2000)
        return .init(entry: entry, bytes: bytes, document: doc)
    }
}
#endif
