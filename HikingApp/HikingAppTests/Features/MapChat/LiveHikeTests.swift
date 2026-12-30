import MapKit
import SceneKit
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class LiveHikeTests: XCTestCase {
    @MainActor func testTrailActingKeepsFeetPlantedAndSeparatesPerformances() throws {
        var durations = Set<Double>()
        for look in TrailLook.presets {
            let first = TrailActing(look, slot: 0, rise: 0)
            let next = TrailActing(look, slot: 1, rise: 0)
            XCTAssertNotEqual(first.offset, next.offset)
            XCTAssertTrue(durations.insert(first.duration).inserted)
            let score = TrailActing.scores[look.silhouette]
            XCTAssertEqual(score.first?.time, 0)
            XCTAssertTrue(zip(score, score.dropFirst()).allSatisfy { $0.time < $1.time })
            XCTAssertTrue(score.allSatisfy { $0.time < 8 && abs($0.shift) + $0.bend <= 1 })

            let canvas = TrailCastStage.mapCanvas(for: look)
            defer { canvas.isPlaying = false }
            let root = try XCTUnwrap(canvas.scene?.rootNode)
            func part(_ name: String) throws -> SCNNode {
                try XCTUnwrap(root.childNode(withName: name, recursively: true))
            }
            func positions(_ geo: SCNGeometry) throws -> [SIMD3<Float>] {
                let source = try XCTUnwrap(geo.sources(for: .vertex).first)
                return source.data.withUnsafeBytes { data in
                    (0..<source.vectorCount).map { index in
                        let offset = index * source.dataStride + source.dataOffset
                        func read(_ axis: Int) -> Float {
                            data.loadUnaligned(fromByteOffset: offset + 4*axis, as: Float.self)
                        }
                        return SIMD3(read(0), read(1), read(2))
                    }
                }
            }
            for key in ["boots", "rightBoot"] {
                let node = try part(key)
                let neutral = try positions(XCTUnwrap(node.geometry))
                let shapes = try XCTUnwrap(node.morpher?.targets)
                XCTAssertEqual(shapes.count, 3)
                for shape in shapes {
                    let changed = try positions(shape)
                    XCTAssertEqual(neutral.count, changed.count)
                    let pairs = zip(neutral, changed)
                    XCTAssertTrue(pairs.allSatisfy { $0.y > 0.23 || $0 == $1 })
                    XCTAssertTrue(pairs.contains { $0.y > 0.4 && $0 != $1 })
                }
            }
            for key in ["eyes", "pupils", "brows", "smile", "face"] {
                XCTAssertFalse(try XCTUnwrap(part(key).morpher).animationKeys.isEmpty)
            }
            XCTAssertTrue(try part("stance").animationKeys.contains("reach"))
            if look.gear == 2 { XCTAssertTrue(try part("pole").animationKeys.contains("plant")) }
        }
    }

    @MainActor func testHeadshotsAreDistinctAndReuseRenderedImages() throws {
        var looks = TrailLook.presets
        #if DEBUG
        looks.append(contentsOf: TrailLook.characters.map { TrailLook(character:$0) })
        #endif
        var images = Set<Data>()
        for look in looks {
            let result = try XCTUnwrap(TrailCastStage.portraitImage(look))
            XCTAssertTrue(result === TrailCastStage.portraitImage(look))
            XCTAssertEqual(result.size, CGSize(width:320,height:320))
            XCTAssertTrue(images.insert(try XCTUnwrap(result.pngData())).inserted)
        }
    }

    @MainActor func testTrailStylesSurviveGearChangesAndRenderDistinctMarkers() throws {
        let legacy = Data(#"{"hair":2,"hat":1,"coat":3,"gear":3,"skill":2}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TrailLook.self, from: legacy).silhouette, 2)
        var markers = Set<Data>()
        for (index, preset) in TrailLook.presets.enumerated() {
            XCTAssertEqual(preset.silhouette, index)
            var sameEquipment = TrailLook.presets[0]
            sameEquipment.style = preset.style
            let saved = try JSONEncoder().encode(sameEquipment)
            let restored = try JSONDecoder().decode(TrailLook.self, from: saved)
            XCTAssertEqual(restored.silhouette, index)
            let image = try XCTUnwrap(PlazaScene.mapMarker(for: restored))
            XCTAssertTrue(markers.insert(try XCTUnwrap(image.pngData())).inserted)
            let stage = TrailCastStage.mapCanvas(for: preset)
            defer { stage.isPlaying = false }
            let root = try XCTUnwrap(stage.scene?.rootNode)
            for key in ["face", "eyes", "trim", "boots", "rightBoot"] {
                XCTAssertNotNil(root.childNode(withName: key, recursively: true)?.geometry)
            }
        }
    }

    #if DEBUG
    @MainActor func testLiveMapUsesSelectedPersonsCharacter() async throws {
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        let layer = LiveAvatarLayer()
        let server = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server,
                                     keychainService: "Hiking.MapTests.\(UUID())")
        let runtime = ChatRuntime(api: DestinationAPI(baseURL: server, accountID: nil, tokens: auth),
                                  store: try ChatStore(directory: nil))
        defer { window.isHidden = true; runtime.stop() }
        var person = LivePerson(id: "peer", author: .init(id: "peer", name: "徒步者"),
                                area: "合肥市包河区附近", coordinate: .init(latitude: 31.82, longitude: 117.31),
                                sampledAt: Date(), expiresAt: Date().addingTimeInterval(90))
        person.look = TrailLook(character: "Russell")
        let map = HikingLiveMapSurface(layer: layer, people: [person], destination: nil, routes: [],
            places: [], now: Date(), selectedID: .constant(nil), showTracks: false, mode: .standard,
            location: nil, recenter: 0, reduceMotion: true, home: .channel("fixture"))
        let panel = HikingLivePeoplePanel(layer: layer, live: RecordingLiveSession(), profile: { _ in }, onDirect: { _,_ in })
        let host = UIHostingController(rootView: map.ignoresSafeArea().overlay(alignment: .bottom) {
            panel.environment(runtime)
        })
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let surface = try XCTUnwrap(layer.hike.map)
        let pin = try XCTUnwrap(surface.annotations.compactMap { $0 as? LivePersonPin }.first)
        surface.setRegion(.init(center: pin.coordinate, latitudinalMeters: 550, longitudinalMeters: 550), animated: false)
        XCTAssertTrue(layer.select(pin, on: surface))
        try await Task.sleep(for: .seconds(2))
        let view = try XCTUnwrap(surface.view(for: pin) as? LiveAvatarView)
        if UIAccessibility.isReduceMotionEnabled {
            XCTAssertTrue(view.image === PlazaScene.mapMarker(for: try XCTUnwrap(person.look)))
        } else {
            let stage = try XCTUnwrap(view.characterView)
            XCTAssertTrue(stage.isPlaying)
            XCTAssertFalse(stage.isUserInteractionEnabled)
            let before = try XCTUnwrap(stage.snapshot().pngData())
            try await Task.sleep(for: .milliseconds(690))
            XCTAssertNotEqual(before, stage.snapshot().pngData())
        }
        let shot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: shot)
        attachment.name = "SelectedMap"
        attachment.lifetime = .keepAlways
        add(attachment)
        layer.dismiss()
        XCTAssertNil(view.characterView)
    }

    @MainActor func testSelectedMapLookAndReuse() throws {
        var person = LivePerson(id: "peer", author: .init(id: "peer", name: "徒步者"),
                                area: "附近", coordinate: .init(latitude: 31, longitude: 117),
                                sampledAt: Date(), expiresAt: Date().addingTimeInterval(90))
        let pin = LivePersonPin(person)
        pin.showsHiker = true
        let view = LiveAvatarView(annotation: pin, reuseIdentifier: "pin")
        view.bind(person, now: Date())
        let fallback = try XCTUnwrap(view.image)
        var frames = Set<Data>()
        for name in TrailLook.characters + ["Custom"] {
            var look = TrailLook.presets[0]
            if name != "Custom" { look.character = name }
            person.look = look
            view.bind(person, now: Date())
            let image = try XCTUnwrap(view.image)
            XCTAssertTrue(image === PlazaScene.mapMarker(for: look))
            XCTAssertEqual(image.size.height, 64)
            XCTAssertTrue(frames.insert(try XCTUnwrap(image.pngData())).inserted)
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        person.look = nil
        view.bind(person, now: Date())
        XCTAssertTrue(view.image === fallback)
        pin.showsHiker = false
        view.refreshAppearance()
        XCTAssertEqual(view.bounds.height, 52)
        XCTAssertTrue(view.image === fallback)
        view.prepareForReuse()
        XCTAssertNil(view.image)
    }
    #endif

    @MainActor func testTeamOnlyDraftDoesNotPublishOrSendAvatarSession() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HikingTrackStore(directory: directory)
        store.setCloudVisibility(owner: 34)
        var hike = HikingTrackHeader(activity: "徒步")
        try store.save(hike, fixes: [(0, CLLocation(latitude: 31.2, longitude: 117.4))])
        try store.authorizeLiveActivity(hike.id, owner: 34, publish: false)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 34).isEmpty)
        XCTAssertTrue(try store.photoTransfers(owner: 34, consentOnly: true, teamDraft: hike.id).isEmpty)
        let marker = directory.appending(path: "marker")
        try Data("[]".utf8).write(to: marker)
        let session = UUID()
        let update = try LiveUpdate(session: nil, teamSession: session, markers: .init(marker), track: nil)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        XCTAssertEqual(wire["team_session"] as? String, session.uuidString)
        XCTAssertNil(wire["session"])
        hike.endedAt = Date()
        try store.save(hike)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 34).isEmpty)
    }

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
        let layer = LiveAvatarLayer()
        let person = LivePerson(id: "peer", author: .init(id: "peer", name: "徒步者"),
                                area: "合肥市包河区附近", coordinate: .init(latitude: 31, longitude: 117),
                                sampledAt: Date(), expiresAt: Date().addingTimeInterval(90))
        func height() -> CGFloat {
            let card = HikingLivePeoplePanel(layer: layer, live: RecordingLiveSession(), profile: { _ in }, onDirect: { _, _ in })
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
        let layer = LiveAvatarLayer()
        let origin = CLLocationCoordinate2D(latitude: 31, longitude: 117)
        let person = LivePerson(id: "peer", author: .init(id: "peer", name: "徒步者"),
                                area: "附近", coordinate: origin,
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
        XCTAssertEqual(layer.view(for: restored, on: returned)?.image?.size.height, 64)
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
