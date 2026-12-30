import CoreLocation
import SwiftUI
import MapKit
import XCTest
@testable import HikingApp

nonisolated final class RecordingChannelTests: XCTestCase {
    nonisolated private final class FixSource: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedAlways }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testNearbyGuidanceDistinguishesCloudBlockFromOfflineAndCellular() {
        typealias Issue = RecordingDiscoveryIssue
        let lost = URLError(.notConnectedToInternet)
        XCTAssertEqual(Issue.classify(lost, cloudBlocked: true), .cloud)
        XCTAssertEqual(Issue.classify(lost, cloudBlocked: true, offline: true), .offline)
        XCTAssertEqual(Issue.classify(lost, cloudBlocked: false), .offline)
        XCTAssertEqual(Issue.classify(lost, cloudBlocked: true, cellularDenied: true, offline: true), .cellular)
        XCTAssertEqual(Issue.classify(URLError(.dataNotAllowed), cloudBlocked: false), .cellular)
        XCTAssertEqual(Issue.classify(DestinationAPIError.http(502, nil), cloudBlocked: false), .service)
        XCTAssertFalse(Issue.classify(DestinationAPIError.signIn, cloudBlocked: false).canRecover)
    }

    @MainActor func testAutomaticEntryRespectsManualExitAndClose() {
        let live = RecordingLiveSession()
        XCTAssertTrue(live.canAutoEnter)
        live.closeMapInteraction()
        XCTAssertTrue(live.canAutoEnter)
        live.openPlaceSheet()
        XCTAssertFalse(live.canAutoEnter)
        live.dismissSheet()
        XCTAssertTrue(live.canAutoEnter)
        live.leave()
        XCTAssertFalse(live.canAutoEnter)
        live.endSession()
        XCTAssertTrue(live.canAutoEnter)
        live.disableInteraction()
        live.closeMapInteraction()
        XCTAssertFalse(live.canAutoEnter)
    }

    func testAutomaticPlaceRequiresOpenRoomInsideBoundary() {
        func place(_ match: String, _ state: String) -> ChatDiscovery {
            ChatDiscovery(roomId: match + state, destinationId: "d", title: "山", region: "", state: state, match: match)
        }
        var page = ChatDiscoveryPage(items: [place("nearby", "open"), place("inside", "read_only")], serverTime: "")
        XCTAssertNil(page.insidePlace)
        page.items.append(place("inside", "open"))
        XCTAssertEqual(page.insidePlace?.id, "insideopen")
    }

    func testInviteParsing() throws {
        let code = "012345"
        let link = TeamInviteLink.string(code)
        XCTAssertEqual(TeamInviteLink.extract("邀请你加入晨光小队\n" + link + "\n队伍码 012345"), code)
        XCTAssertEqual(TeamInviteLink.extract("hiking-team:012345"), code)
        for denied in ["hiking://team/123456?join=1", "hiking://team/abc123", "https://team/123456",
                       "hiking://user@team/123456", link + " " + link] {
            XCTAssertNil(TeamInviteLink.extract(denied))
        }
    }

    @MainActor func testCommentsStartExpandedAndReopenAfterEnabling() {
        let live = RecordingLiveSession()
        XCTAssertTrue(live.commentsEnabled && live.expandedComments)
        live.expandedComments = false
        live.commentsEnabled = false
        live.commentsEnabled = true
        XCTAssertTrue(live.expandedComments)
        live.expandedComments = false
        live.disableInteraction()
        XCTAssertTrue(live.expandedComments)
    }

    @MainActor func testClosingInteractionDoesNotEndRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: FixSource(), storeDirectory: directory)
        session.start()
        let id = try XCTUnwrap(session.store?.unfinished()?.id)
        let live = session.liveInteraction
        live.sharing.start()
        live.inputOpen = true
        live.present(.team(.join))
        live.disableInteraction()
        XCTAssertNil(live.sharing.request)
        XCTAssertNil(live.sheet)
        XCTAssertFalse(live.inputOpen)
        XCTAssertFalse(live.team.sharing)
        XCTAssertTrue(live.explicitlyOff)
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(try session.store?.unfinished()?.id, id)
        session.pause()
        XCTAssertNotNil(session.finish())
        XCTAssertFalse(live.explicitlyOff)
    }

    @MainActor func testRecordingSheetKeepsItsHostUntilDismissed() {
        let live = RecordingLiveSession()
        live.previewInvite = "123456"
        live.present(.team(.join))
        live.attachSheet(to: .drawer)
        live.attachSheet(to: .map)
        XCTAssertEqual(live.sheetPresentation?.host, .drawer)
        XCTAssertFalse(live.coversRecordingDrawer)

        live.dismissTeamSheet()
        live.present(.routes)
        XCTAssertEqual(live.sheet?.id, RecordingSheet.team(.join).id)
        XCTAssertTrue(live.sheetPresentation?.isDismissing == true)
        XCTAssertEqual(live.previewInvite, "123456")
        XCTAssertNil(live.sheetDidDismiss(from: .map))
        XCTAssertEqual(live.sheetDidDismiss(from: .drawer)?.id, RecordingSheet.team(.join).id)
        XCTAssertNil(live.previewInvite)

        live.present(.routes)
        live.dismissTeamSheet()
        XCTAssertEqual(live.sheet?.id, RecordingSheet.routes.id)
    }

    #if targetEnvironment(simulator)
    @MainActor func testDrawerKeepsFooterAndMapStableWhileSafeAreaSettles() {
        let height = RecordingDrawerGeometry.contentHeight
        XCTAssertEqual(height(264, 34, 0), 230)
        XCTAssertEqual(height(252, 34, 12), 230)
        XCTAssertEqual(height(230, 34, 34), 230)
        XCTAssertEqual(height(230, 0, 0), 230)
        XCTAssertEqual(height(0, 34, 0), 0)
    }

    @MainActor func testDrawerDragMovesControlsBeforeReframingMap() async throws {
        let geometry = RecordingDrawerGeometry()
        geometry.measure(94)
        for height in 95...250 { geometry.measure(CGFloat(height)) }
        XCTAssertEqual(geometry.height, 250)
        XCTAssertEqual(geometry.mapHeight, 94)
        for _ in 0..<50 where geometry.mapHeight != 250 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(geometry.mapHeight, 250)
        geometry.measure(0)
        geometry.measure(250.25)
        XCTAssertEqual(geometry.height, 250)
    }

    @MainActor func testRecordingDrawerKeyboardAndConversationPhotoFlow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FixSource()
        let record = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        addTeardownBlock { @MainActor [weak store = record.store] in
            // UIKit releases its presentations after the hosting window goes away.
            for _ in 0..<50 where store != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            if store == nil { try? FileManager.default.removeItem(at: directory) }
        }
        let live = record.liveInteraction
        let url = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                     keychainService: "Hiking.ChatTests.\(UUID())")
        let api = DestinationAPI(baseURL: url, accountID: 1, tokens: auth)
        let time = ISO8601DateFormatter().string(from: Date())
        let room = ChatRoom(roomId: UUID().uuidString.lowercased(), title: "森林公园", type: "destination",
            state: "open", revision: 1, timezone: "Asia/Shanghai", capabilities: ["read", "send"],
            visibilityRevision: 4, serverTime: time, destinationId: "park")
        let until = Date().addingTimeInterval(3600).ISO8601Format()
        let photo = ChatAttachment(id: "image", source: "album", width: 900, height: 700,
                                   availableVariants: ["thumb", "display"], version: 1, visibility: "visible")
        let message = ChatMessage(id: "m", roomId: room.id, version: 1, publishSeq: "1", mine: true,
                                  clientMessageId: UUID().uuidString.lowercased(),
                                  kind: "image", schemaVersion: 1, attachments: [photo],
                                  submittedAt: time, publishedAt: time, expiresAt: until)
        let store = try ChatStore(directory: nil)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let history = try encoder.encode(ChatHistory(items: [message], watermark: "1", visibilityRevision: 4, serverTime: time))
        let detail = try encoder.encode(room)
        let read = try encoder.encode(ChatThread(roomId: room.id, type: room.type, title: room.title, folder: "main",
            unread: 0, pinned: false, muted: false, followed: false, lastReadSeq: "1", visibilityRevision: 4, revision: 1))
        let runtime = ChatRuntime(api: api, exchange: { method, path, _, _, _ in
            if path.hasSuffix("/me/") { return read }
            if path.hasSuffix("/messages/") { return history }
            if path.hasSuffix("/\(room.id)/") { return detail }
            throw URLError(.notConnectedToInternet)
        }, store: store)
        record.start()
        let place = ChatDiscovery(roomId: room.id, destinationId: "park", title: room.title, region: "", state: "open", match: "inside")
        live.mapEntry = .init(account: 1, channel: .place(place), comments: false)
        await live.autoEnter(recording: record, runtime: runtime)
        XCTAssertNil(live.mapEntry)
        XCTAssertEqual(live.roomID, place.id)
        XCTAssertFalse(live.commentsEnabled)
        XCTAssertNil(live.sharing.request)
        live.commentsEnabled = true
        XCTAssertTrue(live.inPlace)

        let link = ChatLink(mediaId: photo.id, variant: "display", available: true, resourceRev: 1, readValidUntil: until)
        let rect = CGRect(x: 0, y: 0, width: 900, height: 700)
        let data = UIGraphicsImageRenderer(bounds: rect).jpegData(withCompressionQuality: 0.9) {
            UIColor.green.setFill()
            $0.fill(rect)
        }
        try await store.saveMedia(data, link: link, room: room.id, messageID: message.id)
        _ = try await runtime.thumbnail(photo, pixels: 320)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        func screen(_ phase: ScenePhase) -> some View {
            HikingRecordingView(session: record, onClose: {})
                .environment(\.scenePhase, phase)
                .environmentObject(record).environment(runtime).environment(\.destinationAPI, api)
        }
        let host = UIHostingController(rootView: screen(.active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            runtime.stop()
            record.finish()
        }
        func find<T: UIView>(_ root: UIView, _ type: T.Type) -> T? {
            if let view = root as? T { return view }
            for child in root.subviews {
                if let view = find(child, type) { return view }
            }
            return nil
        }
        func responder(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            for child in view.subviews {
                if let found = responder(in: child) { return found }
            }
            return nil
        }
        let root = try XCTUnwrap(window.rootViewController)
        for _ in 0..<100 {
            if let sheet = root.presentedViewController, !sheet.isBeingPresented,
               sheet.view.window != nil, find(window, ChatPhotoView.self) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let drawer = try XCTUnwrap(root.presentedViewController)
        let initialHeight = drawer.view.bounds.height
        live.openPlaceSheet()
        XCTAssertEqual(live.sheet?.id, RecordingSheet.place.id)
        XCTAssertFalse(live.coversRecordingDrawer)
        for _ in 0..<100 {
            if let details = drawer.presentedViewController, !details.isBeingPresented,
               details.view.window != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let details = try XCTUnwrap(drawer.presentedViewController)
        XCTAssertEqual(live.sheetPresentation?.host, .drawer)
        XCTAssertTrue(root.presentedViewController === drawer)
        // Leaving, browsing and re-entering must reuse this sheet, even over the recorder drawer.
        let activity = try XCTUnwrap(record.liveRecordID)
        live.sharing.start()
        live.leave()
        XCTAssertNil(live.sharing.request)
        XCTAssertFalse(live.inPlace)
        XCTAssertFalse(live.canAutoEnter)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(drawer.presentedViewController === details)
        XCTAssertEqual(live.sheetPresentation?.isDismissing, false)
        try await live.enter(place, runtime: runtime)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(live.inPlace)
        XCTAssertTrue(drawer.presentedViewController === details)
        XCTAssertEqual(record.liveRecordID, activity)
        XCTAssertEqual(record.phase, .recording)
        details.dismiss(animated: true)
        for _ in 0..<100 where live.sheet != nil || drawer.presentedViewController != nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNil(live.sheet)
        XCTAssertTrue(live.inPlace)
        XCTAssertTrue(root.presentedViewController === drawer)
        XCTAssertEqual(drawer.view.bounds.height, initialHeight, accuracy: 1)
        for _ in 0..<2 {
            let image = try XCTUnwrap(find(window, ChatPhotoView.self))
            XCTAssertTrue(image.accessibilityActivate())
            XCTAssertTrue(live.session.viewingImage, "Start preview synchronously, even before the first disk decode")
            for _ in 0..<100 where drawer.presentedViewController == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(root.presentedViewController === drawer)
            let viewer = try XCTUnwrap(drawer.presentedViewController)
            if !UIAccessibility.isReduceMotionEnabled { XCTAssertNotNil(viewer.preferredTransition) }
            for _ in 0..<100 where viewer.isBeingPresented || viewer.view.window == nil || runtime.cachedViewerImage(photo) == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNotNil(viewer.view.window)
            XCTAssertTrue(live.session.viewingImage)
            XCTAssertEqual(record.phase, .recording)
            XCTAssertEqual(runtime.thumbnailFrames.viewer.decodes, 1)
            viewer.dismiss(animated: true)
            for _ in 0..<100 where live.session.viewingImage {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(live.session.viewingImage)
            XCTAssertNil(drawer.presentedViewController)
            XCTAssertTrue(root.presentedViewController === drawer)
            XCTAssertEqual(drawer.view.bounds.height, initialHeight, accuracy: 1)
        }

        // Opening from the idle map should never dismiss and recreate the drawer.
        live.openMapChat()
        live.openMapChat()
        for _ in 0..<100 {
            if let chat = drawer.presentedViewController, !chat.isBeingPresented,
               find(chat.view, ChatPhotoView.self) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let chat = try XCTUnwrap(drawer.presentedViewController)
        XCTAssertNotNil(find(chat.view, ChatPhotoView.self))
        if !UIAccessibility.isReduceMotionEnabled { XCTAssertNotNil(chat.preferredTransition) }
        XCTAssertTrue(live.showingChat && live.chatOverDrawer)
        XCTAssertTrue(root.presentedViewController === drawer)
        chat.dismiss(animated: true)
        for _ in 0..<100 where drawer.presentedViewController != nil || live.showingChat {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(root.presentedViewController === drawer)
        XCTAssertEqual(drawer.view.bounds.height, initialHeight, accuracy: 1)
        XCTAssertEqual(record.phase, .recording)
        XCTAssertFalse(live.showingChat || live.chatTransitionActive)
        let mapCanvas = try XCTUnwrap(find(window, TrailMapCanvas.self))
        let initialSize = mapCanvas.bounds.size
        live.startMapInput(in: room.id)
        XCTAssertTrue(live.inputOpen, "Do not wait for the drawer dismissal")
        for _ in 0..<100 where !live.composing || root.presentedViewController != nil || responder(in: window) == nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(live.composing)
        XCTAssertNil(root.presentedViewController)
        let field = try XCTUnwrap(responder(in: window) as? UIKeyInput)
        field.insertText("在路口集合")
        for _ in 0..<50 where runtime.draft(for: room.id) != "在路口集合" {
            try await Task.sleep(for: .milliseconds(20))
        }
        // The screenshot notification may arrive AFTER UIKit has hidden the keyboard,
        // with no inactive scene phase at all.
        window.endEditing(true)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(live.inputOpen, "A transient responder loss must not remove the map editor")
        NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        for _ in 0..<100 where !(responder(in: window) is UIKeyInput) {
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try XCTUnwrap(responder(in: window) as? UIKeyInput)
        XCTAssertEqual(runtime.draft(for: room.id), "在路口集合")
        // Simulate the screenshot overlay taking the responder while the scene is inactive.
        host.rootView = screen(.inactive)
        try await Task.sleep(for: .milliseconds(100))
        window.endEditing(true)
        NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(live.inputOpen)
        XCTAssertNil(root.presentedViewController)
        host.rootView = screen(.active)
        for _ in 0..<100 where !(responder(in: window) is UIKeyInput) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(responder(in: window) is UIKeyInput, "input=\(live.inputOpen) composing=\(live.composing) keyboard=\(live.mapKeyboardVisible) responder=\(String(describing: responder(in: window)))")
        XCTAssertEqual(runtime.draft(for: room.id), "在路口集合")
        XCTAssertEqual(mapCanvas.bounds.size, initialSize)
        XCTAssertTrue(find(window, TrailMapCanvas.self) === mapCanvas)
        // FocusState can clear before the software keyboard has finished its animation.
        let keyboardHidden = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                XCTAssertFalse(live.showingChat, "The map must still be on screen when the keyboard finishes hiding")
                XCTAssertNotNil(mapCanvas.window)
            }
        }
        let requested = ContinuousClock.now
        live.openMapChat()
        live.openMapChat()
        XCTAssertTrue(live.openingChat)
        XCTAssertFalse(live.showingChat, "Wait for the map text field to resign first")
        for _ in 0..<100 {
            if let page = root.presentedViewController, !page.isBeingPresented, let list = find(page.view, UICollectionView.self),
               find(list, ChatPhotoView.self) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        NotificationCenter.default.removeObserver(keyboardHidden)
        XCTAssertLessThan(requested.duration(to: .now), .seconds(5))
        XCTAssertTrue(live.showingChat)
        XCTAssertFalse(live.inputOpen || live.composing || live.openingChat)
        XCTAssertEqual(runtime.draft(for: room.id), "在路口集合")
        let page = try XCTUnwrap(root.presentedViewController)
        if !UIAccessibility.isReduceMotionEnabled { XCTAssertNotNil(page.preferredTransition) }
        let list = try XCTUnwrap(find(page.view, UICollectionView.self))
        let image = try XCTUnwrap(find(list, ChatPhotoView.self))
        let offset = list.contentOffset.y
        runtime.thumbnailFrames.viewer.release()
        XCTAssertTrue(image.accessibilityActivate())
        XCTAssertTrue(live.session.viewingImage)
        for _ in 0..<100 where page.presentedViewController == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let viewer = try XCTUnwrap(page.presentedViewController)
        if !UIAccessibility.isReduceMotionEnabled { XCTAssertNotNil(viewer.preferredTransition) }
        for _ in 0..<100 where viewer.isBeingPresented || runtime.cachedViewerImage(photo) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(viewer.view.window)
        XCTAssertEqual(runtime.thumbnailFrames.viewer.decodes, 2)
        // Recycling the tapped cell and changing appearance must not close the gallery.
        list.reloadData()
        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(page.presentedViewController === viewer)
        XCTAssertTrue(live.session.viewingImage)
        XCTAssertEqual(record.phase, .recording)
        runtime.activeRoom?.visibilityRevision += 1
        for _ in 0..<100 where live.session.viewingImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(live.session.viewingImage)
        XCTAssertTrue(live.showingChat)
        XCTAssertNil(page.presentedViewController)
        XCTAssertEqual(list.contentOffset.y, offset, accuracy: 1)

        // The recorder keeps accepting fixes while the hidden map defers rendering.
        let now = Date()
        record.locationManager(manager, didUpdateLocations: [
            CLLocation(coordinate: .init(latitude: 27.455, longitude: 114.17), altitude: 1500,
                       horizontalAccuracy: 5, verticalAccuracy: 2, timestamp: now.addingTimeInterval(-3)),
            CLLocation(coordinate: .init(latitude: 27.45508, longitude: 114.17), altitude: 1505,
                       horizontalAccuracy: 5, verticalAccuracy: 2, timestamp: now)
        ])
        XCTAssertEqual(record.segments.map(\.count), [2])
        XCTAssertFalse(mapCanvas.overlays.contains { $0 is MKPolyline })
        live.showingChat = false
        for _ in 0..<100 where live.chatTransitionActive || root.presentedViewController == nil || root.presentedViewController?.isBeingPresented == true {
            try await Task.sleep(for: .milliseconds(30))
        }
        for _ in 0..<100 where mapCanvas.window == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(find(window, TrailMapCanvas.self) === mapCanvas, "Original map window=\(String(describing: mapCanvas.window)), visible map=\(String(describing: find(window, TrailMapCanvas.self)))")
        XCTAssertEqual(mapCanvas.bounds.size, initialSize)
        XCTAssertTrue(mapCanvas.overlays.contains { $0 is MKPolyline }, "Apply the latest track when returning")
        let restored = try XCTUnwrap(root.presentedViewController)
        XCTAssertEqual(restored.view.bounds.height, initialHeight, accuracy: 1)
        // A second tap while the drawer is moving must queue just one navigation.
        live.startMapInput(in: room.id)
        live.openMapChat()
        live.openMapChat()
        for _ in 0..<100 where !live.showingChat || find(window, ChatInputBar.self) == nil ||
            root.presentedViewController?.isBeingPresented != false {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(live.showingChat)
        XCTAssertFalse(live.inputOpen || live.composing || live.openingChat)
        let repeated = try XCTUnwrap(root.presentedViewController)
        if !UIAccessibility.isReduceMotionEnabled { XCTAssertNotNil(repeated.preferredTransition) }
        XCTAssertEqual(record.phase, .recording)
        live.showingChat = false
        for _ in 0..<100 where live.chatTransitionActive || root.presentedViewController == nil || root.presentedViewController?.isBeingPresented == true {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNotNil(root.presentedViewController)
    }

    // Opt-in smoke test: only local, disposable Django fixtures in the simulator sandbox.
    @MainActor func testLocalRecordingTeamFlow() async throws {
        struct Fixture: Decodable {
            struct Geometry: Decodable { let kind, digest, geojson: String }
            let account, nearby_account: Int64
            let nearby_plan, plan, room, destination, place, route, teammate_session: String
            let geometry: [Geometry]
        }
        let folder = URL.documentsDirectory.appendingPathComponent("HK27")
        let source = folder.appendingPathComponent("info")
        guard FileManager.default.fileExists(atPath: source.path) else { throw XCTSkip("需要隔离的 HK27 本地服务和测试账号") }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: source))
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18947"))
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: "HK27.test")
        let access = try String(contentsOf: folder.appendingPathComponent("token"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        await tokens.setTokens(.init(accessToken: access, refreshToken: "", expiresAt: Date().addingTimeInterval(1800), tokenType: "Bearer"))
        let api = DestinationAPI(baseURL: url, accountID: fixture.account, tokens: tokens)
        // Keep production geometry decoding and integrity checks, without external storage.
        let cache = HikingCache.shared
        for object in fixture.geometry {
            let data = Data(object.geojson.utf8)
            let key = HikingCacheKey(.resource, scope: "public", parts: [
                HikingRouteAccess.namespace(url), "geometry", object.kind, object.digest, String(data.count)
            ])
            await cache.store(data, for: key, generation: await cache.generation(for: key))
        }
        let chat = ChatRuntime(api: api, store: try ChatStore(directory: nil))
        ChatDiagnostics.shared.record(.network, api: api, code: -1009)
        try await ChatDiagnostics.shared.flush(chat.api)
        XCTAssertTrue(ChatDiagnostics.shared.pending(api).isEmpty)
        let placePage: ChatAvatars = try await chat.api.get("rooms/\(fixture.place)/avatar-shares/")
        let guideAvatar = try XCTUnwrap(placePage.items.first { $0.team?.planId == fixture.nearby_plan })
        XCTAssertEqual(guideAvatar.team?.role, "leader")
        XCTAssertNil(chat.activeRoom)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FixSource()
        let record = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        record.start()
        let activity = try XCTUnwrap(record.store?.unfinished()?.id)
        let live = record.liveInteraction
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: HikingRecordingView(session: record, onClose: {})
            // A standalone UIKit hosting window does not inherit the app's SwiftUI Scene.
            .environment(\.scenePhase, scene.activationState == .foregroundActive ? .active : .inactive)
            .environmentObject(record).environment(chat).environment(\.destinationAPI, api))
        window.makeKeyAndVisible()
        defer { live.endSession(); chat.stop(); window.isHidden = true; window.rootViewController = nil }
        var accuracy = 300.0
        func fix() {
            let loc = CLLocation(coordinate: .init(latitude: 27.450, longitude: 114.140), altitude: 1327,
                                 horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: .now)
            record.locationManager(manager, didUpdateLocations: [loc])
        }
        func snap(_ name: String, _ delay: Int = 2100) async throws {
            fix()
            try await Task.sleep(for: .milliseconds(delay))
            let png = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }.pngData()
            try XCTUnwrap(png).write(to: folder.appendingPathComponent(name + ".png"))
            try await Task.sleep(for: .milliseconds(550))
        }
        // Weak GPS does not center MapKit. Simulate panning to the fixture area.
        try await Task.sleep(for: .seconds(1))
        let nearbyMap = try XCTUnwrap(canvas(window))
        nearbyMap.setRegion(MKCoordinateRegion(center: .init(latitude: 27.45, longitude: 114.14),
                                             latitudinalMeters: 5000, longitudinalMeters: 5000), animated: false)
        try await snap("start", 4300)
        XCTAssertEqual(live.roomID, fixture.room)
        XCTAssertTrue(live.activeTeam)
        XCTAssertNil(record.reliableRecordingFix(at: .now))
        // The viewer has no usable fix, but the two teammates must still be rendered.
        for _ in 0..<60 where live.team.mapPeople.count < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThanOrEqual(live.people.count, 2)
        XCTAssertTrue(live.people.allSatisfy(\.teamOnly))
        XCTAssertEqual(Set(nearbyMap.annotations.compactMap { ($0 as? LivePersonPin)?.id }), Set(live.people.map(\.id)))
        // Enough for nearby discovery, still insufficient for automatic room entry.
        accuracy = 70
        fix()
        for _ in 0..<60 where !live.people.contains(where: { $0.id == guideAvatar.id }) {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(live.team.sharing)
        let publicTeam = try XCTUnwrap(live.people.first { $0.id == guideAvatar.id }?.team)
        let marker = try XCTUnwrap(nearbyMap.annotations.compactMap { $0 as? LivePersonPin }.first { $0.id == guideAvatar.id })
        XCTAssertEqual(publicTeam.id, fixture.nearby_plan)
        try await snap("discovery", 900)
        // Teammates and public people share a single cluster at overview scale.
        // Zoom to the person before selecting the individual annotation.
        nearbyMap.setRegion(MKCoordinateRegion(center: marker.coordinate,
                            latitudinalMeters: 650, longitudinalMeters: 650), animated: false)
        try await snap("individual", 900)
        let markerView = try XCTUnwrap(nearbyMap.view(for: marker) as? LiveAvatarView)
        XCTAssertTrue(nearbyMap.bounds.contains(nearbyMap.convert(marker.coordinate, toPointTo: nearbyMap)))
        XCTAssertFalse(markerView.isHidden)
        nearbyMap.delegate?.mapView?(nearbyMap, didSelect: markerView)
        try await snap("nearby")
        XCTAssertNil(record.reliableRecordingFix(at: .now))
        XCTAssertTrue(live.showingPeople)
        XCTAssertEqual(live.selection.selection.first?.team, publicTeam)
        XCTAssertNil(live.sheet)
        live.selection.dismiss()
        try await Task.sleep(for: .milliseconds(550))
        let applied = try await live.team.joinFromMap(planID: publicTeam.id, action: "apply")
        XCTAssertEqual(applied.status, "pending")
        let withdrawn = try await live.team.joinFromMap(planID: publicTeam.id, action: "withdraw")
        XCTAssertEqual(withdrawn.status, "available")
        _ = try await live.team.joinFromMap(planID: publicTeam.id, action: "apply")
        let guideTokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: "HK29.test")
        let guideAccess = try String(contentsOf: folder.appendingPathComponent("nearby-token"), encoding: .utf8)
        await guideTokens.setTokens(.init(accessToken: guideAccess.trimmingCharacters(in: .whitespacesAndNewlines),
                                         refreshToken: "", expiresAt: Date().addingTimeInterval(1800), tokenType: "Bearer"))
        let guide = ChatRuntime(api: DestinationAPI(baseURL: url, accountID: fixture.nearby_account, tokens: guideTokens),
                                store: try ChatStore(directory: nil))
        let leader = TrailTeamSession()
        leader.bind(guide, recording: false)
        leader.enter(try await leader.fetch(planID: publicTeam.id))
        try await leader.act("approve", targetId: XCTUnwrap(leader.team?.requests.first?.id))
        let approved = try await live.team.joinFromMap(planID: publicTeam.id, action: "status")
        XCTAssertEqual(approved.status, "member")
        accuracy = 6
        XCTAssertTrue(live.team.sharing)
        leader.close()
        guide.stop()
        try await snap("automatic-place", 4500)
        XCTAssertEqual(live.roomID, fixture.place)
        XCTAssertEqual(live.team.team?.id, fixture.plan)
        XCTAssertTrue(live.team.sharing)
        XCTAssertNil(live.sharing.request)
        live.present(.team(.join))
        try await snap("join")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(600))
        var draft = HikingPlanDraft()
        draft.fields.title = "晨光小队"
        draft.fields.destinationID = fixture.destination
        draft.fields.visibility = .invite
        draft.fields.setSchedule()
        let saved = try await api.createPlan(.init(draft: draft, isCreate: true), key: UUID())
        let temporary = try await api.publishPlan(saved.id, revision: saved.revision, visibility: "invite", key: UUID())
        try await live.enterTeam(temporary.id, runtime: chat)
        XCTAssertTrue(live.team.team?.isLeader == true)
        for _ in 0..<100 where !live.team.sharing || !live.team.mapLocationReady {
            fix()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(live.team.sharing)
        XCTAssertTrue(live.team.mapLocationReady)
        XCTAssertTrue(live.team.team?.mapEnabled == true)
        let publishedTeam = try await live.team.fetch(planID: temporary.id)
        XCTAssertTrue(publishedTeam.mapVisible == true)
        live.present(.team(.details))
        try await snap("visible")
        live.dismissTeamSheet()
        live.team.stopSharing()
        try await Task.sleep(for: .milliseconds(900))
        let stopped = try await live.team.fetch(planID: temporary.id)
        XCTAssertFalse(stopped.mapVisible == true)
        live.present(.team(.invite))
        try await snap("invite")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(700))
        live.present(.team(.route))
        try await snap("chooser", 1900)
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(700))
        let route = try await api.routeVersion(fixture.route)
        XCTAssertTrue(record.selectPublishedReference(route))
        live.present(.team(.route))
        try await snap("leader")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(700))
        try await live.team.act("publish", routeVersionId: fixture.route)
        XCTAssertEqual(live.team.team?.routeVersionId, fixture.route)
        var localRoute = route
        localRoute.teamOnly = true
        let uploaded = try TeamRouteUpload(localRoute)
        try await live.team.act("publish", privateRoute: uploaded)
        let privateID = try XCTUnwrap(live.team.team?.routeVersionId)
        XCTAssertNotEqual(privateID, fixture.route)
        XCTAssertEqual(live.team.team?.teamOnly, true)
        XCTAssertEqual(record.mapReferenceID, fixture.route)
        let privateCopy = try await chat.api.teamRoute(privateID, planID: temporary.id)
        XCTAssertEqual(privateCopy.geometry, route.geometry)
        live.present(.team(.route))
        try await snap("private-route", 1500)
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(700))
        try await live.followTeamRoute(privateID, recording: record, api: api)
        XCTAssertEqual(record.mapReferenceID, "team-" + privateID)
        XCTAssertTrue(live.team.team?.adoptedByMe == true)
        try await live.team.act("clear")
        do {
            _ = try await chat.api.teamRoute(privateID, planID: temporary.id)
            XCTFail("Withdrawn private route was still downloadable")
        } catch DestinationAPIError.http(404, _) {}
        try await live.team.act("end")
        XCTAssertEqual(record.mapReferenceID, "team-" + privateID)
        try record.applySavedReference(nil)
        try await Task.sleep(for: .milliseconds(600))
        try await live.enterTeam(fixture.plan, runtime: chat)
        XCTAssertEqual(live.roomID, fixture.room)
        XCTAssertTrue(live.activeTeam)
        XCTAssertTrue(live.team.team?.isLeader == false)
        live.present(.team(.route))
        try await snap("route", 2200)
        live.dismissTeamSheet()
        try await live.followTeamRoute(fixture.route, recording: record, api: api)
        XCTAssertTrue(live.team.team?.adoptedByMe == true)
        for _ in 0..<100 where !live.team.sharing || !live.team.mapLocationReady {
            fix()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(live.team.sharing)
        XCTAssertTrue(live.team.mapLocationReady)
        let reply = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: "我到路口了")
        try await chat.send(reply)
        XCTAssertTrue(live.commentsEnabled && live.expandedComments)
        try await snap("team", 1900)
        XCTAssertTrue(live.team.sharing)
        XCTAssertFalse(live.people.isEmpty)
        func canvas(_ view: UIView) -> MKMapView? {
            if let map = view as? TrailMapCanvas { return map }
            for child in view.subviews {
                if let map = canvas(child) { return map }
            }
            return nil
        }
        let map = try XCTUnwrap(canvas(window))
        let pins = map.annotations.compactMap { $0 as? LivePersonPin }
        XCTAssertEqual(pins.count, live.people.count)
        XCTAssertFalse(pins.isEmpty)
        XCTAssertTrue(pins.contains { map.bounds.contains(map.convert($0.coordinate, toPointTo: map)) })
        let teammate = try XCTUnwrap(pins.first { $0.id == fixture.teammate_session })
        map.setRegion(MKCoordinateRegion(center: teammate.coordinate,
                      latitudinalMeters: 800, longitudinalMeters: 800), animated: false)
        try await Task.sleep(for: .milliseconds(800))
        let view = try XCTUnwrap(map.view(for: teammate) as? LiveAvatarView)
        map.delegate?.mapView?(map, didSelect: view)
        for _ in 0..<60 where live.selection.hike.result?.summary == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await snap("team-hike")
        let summary = try XCTUnwrap(live.selection.hike.result?.summary)
        XCTAssertEqual(summary.distance, 2450)
        XCTAssertEqual(summary.reference?.uuidString.lowercased(), fixture.route)
        XCTAssertTrue(live.selection.selection.first?.teamOnly == true)
        live.selection.dismiss()
        live.focus(try XCTUnwrap(live.people.first?.author.id))
        try await snap("focus")
        live.focusedMember = nil
        live.present(.team(.sharing))
        try await snap("team-settings", 1200)
        XCTAssertTrue(record.broadcast.isTeam)
        XCTAssertFalse(record.broadcast.isPublic)
        try record.broadcast.setTeamSharing(false, recording: record)
        XCTAssertTrue(live.team.sharing)
        XCTAssertFalse(record.broadcast.isTeam)
        try record.broadcast.setTeamSharing(true, recording: record)
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(600))
        live.present(.team(.details))
        try await snap("people")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(600))
        live.inputOpen = true
        try await snap("composer")
        live.inputOpen = false
        let text = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: "收到，路口见")
        try await chat.send(text)
        for _ in 0..<50 {
            if chat.messages.contains(where: { $0.clientMessageId == text.id && $0.publishSeq != "0" }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(chat.messages.contains { $0.clientMessageId == text.id && $0.publishSeq != "0" })
        live.showingChat = true
        try await snap("chat", 3200)
        live.showingChat = false
        try await Task.sleep(for: .milliseconds(800))
        let place = ChatDiscovery(roomId: fixture.place, destinationId: fixture.destination, title: "武功山",
                                  region: "江西", state: "open", match: "inside")
        try await live.enter(place, runtime: chat)
        XCTAssertTrue(live.commentsEnabled && live.expandedComments)
        try await snap("place")
        XCTAssertTrue(live.team.sharing)
        XCTAssertFalse(live.activeTeam)
        XCTAssertFalse(live.team.positions.isEmpty)
        XCTAssertTrue(Set(live.team.positions.map(\.id)).isSubset(of: Set(live.people.map(\.id))))
        try record.applySavedReference(nil)
        try await live.followTeamRoute(fixture.route, recording: record, api: api)
        XCTAssertEqual(record.mapReferenceID, fixture.route)
        XCTAssertEqual(live.roomID, fixture.place)
        XCTAssertFalse(chat.messages.contains { $0.clientMessageId == text.id })
        XCTAssertNil(live.sharing.request)
        live.disableInteraction()
        try await snap("off")
        XCTAssertFalse(live.team.sharing)
        XCTAssertNil(live.roomID)
        XCTAssertTrue(live.people.isEmpty)
        XCTAssertFalse(map.annotations.contains { $0 is LivePersonPin })
        XCTAssertEqual(record.mapReferenceID, fixture.route)
        XCTAssertEqual(try record.store?.unfinished()?.id, activity)
        record.pause()
        XCTAssertNotNil(record.finish())
        await tokens.clearTokens()
    }
    #endif
}
