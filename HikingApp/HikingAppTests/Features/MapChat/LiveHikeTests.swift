import MapKit
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class LiveHikeTests: XCTestCase {
    @MainActor func testOpenDraftConsentAndFinalTrackReuse() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HikingTrackStore(directory: directory)
        store.setCloudVisibility(owner: 34)
        var hike = HikingTrackHeader(activity: "徒步")
        let id = try XCTUnwrap(UUID(uuidString: hike.id))
        try store.save(hike, fixes: [(0, CLLocation(latitude: 31.2, longitude: 117.4))])
        XCTAssertThrowsError(try store.authorizeLiveActivity(hike.id, owner: 35))
        try store.authorizeLiveActivity(hike.id, owner: 34)
        XCTAssertTrue(try store.pendingActivitySync(ownerID: 34, dueOnly: false).isEmpty)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 34).contains(hike.id))
        let file = directory.appending(path: "live.gz")
        try HikingTrackStore.exportTrack(directory: directory, activityID: id, recordID: hike.id, to: file)
        let hash = try LiveUpdate.Blob(file).sha
        let track = try await HikingRestoredTrack.open(file, activityID: id)
        XCTAssertEqual(track.segments.first?.points.first?.latitude, 31.2)
        hike.endedAt = Date()
        try store.save(hike)
        try HikingTrackStore.exportTrack(directory: directory, activityID: id, recordID: hike.id, to: file)
        XCTAssertEqual(try LiveUpdate.Blob(file).sha, hash)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 34).contains(hike.id))
        XCTAssertEqual(try store.pendingActivitySync(ownerID: 34, dueOnly: false).count, 1)
        XCTAssertThrowsError(try store.authorizeLiveActivity(hike.id, owner: 34))
    }

    @MainActor func testPersonCardSizesToContentAndReleasesMapOnDismiss() throws {
        let server = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server,
                                     keychainService: "Hiking.CardTests.\(UUID())")
        let runtime = ChatRuntime(api: DestinationAPI(baseURL: server, accountID: nil, tokens: auth),
                                  store: try ChatStore(directory: nil))
        defer { runtime.stop() }
        let layer = LiveAvatarLayer { _ in nil }
        let person = LivePerson(id: "peer", author: .init(id: "peer", name: "徒步者"),
                                area: "合肥市包河区附近", coordinate: .init(latitude: 31, longitude: 117),
                                avatarRevision: "", sampledAt: Date(), expiresAt: Date().addingTimeInterval(90))
        func height() -> CGFloat {
            let card = HikingLivePeoplePanel(layer: layer, profile: { _ in }, onDirect: { _, _ in })
                .environment(runtime)
                .dynamicTypeSize(.large)
            let host = UIHostingController(rootView: card)
            return host.sizeThatFits(in: CGSize(width: 402, height: 874)).height
        }
        layer.show([person])
        XCTAssertTrue((90...165).contains(height()))
        layer.dismiss()
        XCTAssertEqual(height(), 0, accuracy: 1)
    }

    @MainActor func testTemporaryMapRemovalKeepsSelectionUntilExplicitExit() throws {
        let frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let map = MKMapView(frame: frame)
        let layer = LiveAvatarLayer { _ in nil }
        let origin = CLLocationCoordinate2D(latitude: 31, longitude: 117)
        let person = LivePerson(id: "peer", author: .init(id: "peer", name: "徒步者"),
                                area: "附近", coordinate: origin, avatarRevision: "",
                                sampledAt: Date(), expiresAt: Date().addingTimeInterval(90))
        layer.hike.map = map
        layer.apply([person], on: map, now: Date())
        layer.show([person])
        layer.hike.selectAvatar(person.id)
        let pin = try XCTUnwrap(map.annotations.compactMap { $0 as? LivePersonPin }.first)
        XCTAssertTrue(pin.showsHiker)
        let view = try XCTUnwrap(layer.view(for: pin, on: map) as? LiveAvatarView)
        XCTAssertNil(view.clusteringIdentifier)
        XCTAssertEqual(view.image?.size.height, 64)
        layer.hike.draw([[origin, .init(latitude: 31.001, longitude: 117.002)]])
        XCTAssertFalse(map.annotations.contains { $0 is LiveHikePin })
        layer.hike.selected = "marker"
        layer.detach(from: map)
        let returned = MKMapView(frame: frame)
        layer.hike.map = returned
        layer.apply([person], on: returned, now: Date())
        XCTAssertEqual(layer.selection.first?.id, person.id)
        XCTAssertEqual(layer.hike.selected, "marker")
        XCTAssertEqual(returned.overlays.count, 1)
        let restored = try XCTUnwrap(returned.annotations.compactMap { $0 as? LivePersonPin }.first)
        XCTAssertTrue(restored.showsHiker)
        layer.dismiss()
        XCTAssertFalse(restored.showsHiker)
        XCTAssertEqual(layer.view(for: restored, on: returned)?.image?.size.height, 52)
        XCTAssertNil(layer.hike.selected)
        XCTAssertTrue(returned.overlays.isEmpty)
    }

    @MainActor func testMapRefreshPreservesPanAndCloseRestoresViewport() {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let origin = CLLocationCoordinate2D(latitude: 31.22, longitude: 117.42)
        map.setCenter(origin, animated: false)
        let inspector = LiveHikeInspector()
        inspector.map = map
        let line = [origin, CLLocationCoordinate2D(latitude: 31.23, longitude: 117.43)]
        inspector.draw([line])
        XCTAssertEqual(map.overlays.count, 1)
        inspector.toggleFollow()
        inspector.panned()
        XCTAssertFalse(inspector.following)
        let manual = CLLocationCoordinate2D(latitude: 31.3, longitude: 117.5)
        map.setCenter(manual, animated: false)
        inspector.draw([line + [manual]])
        XCTAssertEqual(map.centerCoordinate.latitude, manual.latitude, accuracy: 0.0001)
        inspector.clear()
        XCTAssertTrue(map.overlays.isEmpty)
        XCTAssertEqual(map.centerCoordinate.latitude, origin.latitude, accuracy: 0.0001)
    }

    func testMarkerWireValidation() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = LiveMarker(id: "point", title: "山顶", note: "休息", lat: 31, lon: 117, photos: [UUID(), UUID()])
        try JSONEncoder().encode([first]).write(to: file)
        let decoded = try await LiveHikeInspector.readMarkers(file)
        XCTAssertEqual(decoded.first?.photos, first.photos)
        try JSONEncoder().encode([first, first]).write(to: file)
        do {
            _ = try await LiveHikeInspector.readMarkers(file)
            XCTFail("Duplicate IDs should not reach the map")
        } catch HikingOSSFileError.corruptFile {}
    }
}
