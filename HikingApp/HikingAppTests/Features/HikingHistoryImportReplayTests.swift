#if DEBUG
import XCTest
import SwiftUI
import MapKit
@testable import HikingApp

nonisolated final class HikingHistoryImportReplayTests: XCTestCase {
    @MainActor func testImportedCompletionAutoplaysAndCollapsesIntoDetail() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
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
        let session = try await Self.importTrack(file, in: root)
        let record = try XCTUnwrap(session.records.first)
        let screen = HikingCompletionFlow(session: session, record: record, onOpenRecording: {}, onDone: {})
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
        let source = try await HikingGPXFiles.imported(file)
        XCTAssertEqual(source.document.tracks.count, 1)
        XCTAssertEqual(source.document.markers.count, 2)
    }

    @MainActor static func importTrack(_ file: URL, in root: URL) async throws -> HikingRecordingSession {
        let source = try await HikingGPXFiles.open(file)
        var doc = source.document
        var time = Date(timeIntervalSince1970: 1000)
        for leg in doc.tracks.indices {
            for index in doc.tracks[leg].points.indices {
                doc.tracks[leg].points[index].date = time
                time.addTimeInterval(9)
            }
        }
        let store = try HikingTrackStore(directory: root)
        try await HikingHistoryImport.save(.init(entry: source.entry, bytes: source.bytes, document: doc),
                                           in: store.directory, owner: nil)
        return HikingRecordingSession(storeDirectory: root)
    }
}
#endif
