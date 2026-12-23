import SwiftUI
import UIKit
import XCTest
@testable import HikingApp

nonisolated final class ChatMediaRoundTripTests: XCTestCase {
    @MainActor private func client() throws -> DestinationAPI {
        let base = try XCTUnwrap(URL(string: "https://chat-qa.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base, keychainService: UUID().uuidString)
        return DestinationAPI(baseURL: base, accountID: 2, tokens: auth)
    }

    @MainActor func testDiskFullFrameAndLeaseInvalidation() async throws {
        let time = Date().ISO8601Format()
        let room = ChatRoom(roomId: "r", title: "山路", type: "destination", state: "open", revision: 1,
                            timezone: "Asia/Shanghai", capabilities: ["read"], visibilityRevision: 4, serverTime: time)
        let store = try ChatStore(directory: nil)
        let runtime = ChatRuntime(api: try client(), exchange: { _,_,_,_,_ in
            XCTFail("Unexpected network request")
            throw ChatFailure.image
        }, store: store)
        runtime.activeRoom = room
        defer { runtime.stop() }
        let photo = ChatAttachment(id: "i", source: "album", width: 900, height: 700, quality: "high",
                                   availableVariants: ["thumb","display","high"], version: 3, visibility: "visible")
        let until = Date().addingTimeInterval(3600).ISO8601Format()
        let message = ChatMessage(id: "m", roomId: room.id, version: 1, publishSeq: "1", mine: false,
            kind: "image", schemaVersion: 1, attachments: [photo], submittedAt: time, publishedAt: time, expiresAt: until)
        try await store.history(.init(items: [message], watermark: "1", visibilityRevision: 4, serverTime: time), in: room)
        try await runtime.publish(room)
        let link = ChatLink(mediaId: photo.id, variant: "high", available: true, resourceRev: 3, readValidUntil: until)
        let rect = CGRect(x: 0, y: 0, width: 900, height: 700)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(bounds: rect, format: format).jpegData(withCompressionQuality: 0.9) {
            UIColor.green.setFill()
            $0.fill(rect)
        }
        try await store.saveMedia(data, link: link, room: room.id, messageID: "m", expected: room, messageVersion: 1)
        let jobs = (0..<8).map { _ in Task { try await runtime.viewerImage(photo) } }
        let first = try await jobs[0].value
        XCTAssertEqual(first.cgImage?.width, 900)
        for job in jobs {
            let image = try await job.value
            XCTAssertTrue(first === image)
        }
        XCTAssertEqual(runtime.thumbnailFrames.viewer.decodes, 1)
        XCTAssertTrue(first === runtime.cachedViewerImage(photo))
        var changed = photo
        changed.version = 4
        XCTAssertNil(runtime.cachedViewerImage(changed))
        runtime.thumbnailFrames.viewer.release()
        XCTAssertNil(runtime.cachedViewerImage(photo))
        let disk = try await runtime.localViewerImage(photo)
        XCTAssertEqual(disk?.cgImage?.width, 900)
        try await verifyFirstFrame(runtime, message: message, image: try XCTUnwrap(disk))
        runtime.thumbnailFrames.clear(media: photo.id)
        XCTAssertNil(runtime.cachedViewerImage(photo))
        try await runtime.clearCache(room: room.id, variant: "display")
        let cleared = try await runtime.localViewerImage(photo)
        XCTAssertNil(cleared)
    }

    @MainActor func testColdOfflineAlbumReadsLocalHighWithoutThumbnailGrant() async throws {
        for kind in ["direct", "destination", "team"] {
            let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { ChatDatabase.removeAccount(at: root) }
            let time = Date().addingTimeInterval(-86400 * 2).ISO8601Format()
            let until = Date().addingTimeInterval(86400).ISO8601Format()
            let room = ChatRoom(roomId: "r", title: "山路", type: kind, state: "open", revision: 1,
                timezone: "Asia/Shanghai", capabilities: ["read"], visibilityRevision: 4, serverTime: time)
            let photos = (0...1).map { ordinal in
                ChatAttachment(id: "photo-\(ordinal)", source: "album", width: 900, height: 700, ordinal: ordinal,
                    quality: "high", availableVariants: ["thumb","display","high"], version: 3, visibility: "visible")
            }
            let message = ChatMessage(id: "m", roomId: room.id, version: 1, publishSeq: "1", mine: false,
                kind: "album", schemaVersion: 1, attachments: photos, submittedAt: time, publishedAt: time, expiresAt: until)
            let rect = CGRect(x: 0, y: 0, width: 90, height: 70)
            let bytes = UIGraphicsImageRenderer(bounds: rect).jpegData(withCompressionQuality: 0.9) { $0.fill(rect) }
            do {
                let store = try ChatStore(directory: root)
                var current = room
                current.serverTime = Date().ISO8601Format()
                current.readValidUntil = time
                try await store.history(.init(items: [message], watermark: "1", visibilityRevision: 4,
                                              serverTime: current.serverTime), in: current)
                for photo in photos {
                    let link = ChatLink(mediaId: photo.id, variant: "high", available: true,
                                        resourceRev: 3, readValidUntil: until)
                    try await store.saveMedia(bytes, link: link, room: room.id, messageID: message.id)
                }
            }
            let reopened = try ChatStore(directory: root)
            let runtime = ChatRuntime(api: try client(), exchange: { _,_,_,_,_ in
                XCTFail("Local file caused a network request")
                throw ChatFailure.image
            }, store: reopened)
            defer { runtime.stop() }
            runtime.imageOffline = true
            try await runtime.open(room: room)
            for photo in photos {
                _ = try await runtime.thumbnail(photo, pixels: 320)
                _ = try await runtime.viewerImage(photo)
            }
            XCTAssertEqual(runtime.thumbnails.objectRequests, 0)
            let size = try await reopened.cacheBytes()
            XCTAssertEqual(size, Int64(bytes.count * photos.count))
        }
    }

    @MainActor private func verifyFirstFrame(_ runtime: ChatRuntime, message: ChatMessage, image: UIImage) async throws {
        let attachment = try XCTUnwrap(message.media)
        let room = try XCTUnwrap(runtime.activeRoom)
        let small = try XCTUnwrap(UIImage(systemName: "photo"))
        let selection = ChatPreviewSelection(attachment: attachment, message: message, room: room.id,
            visibility: room.visibilityRevision, archive: runtime.archiveRevision,
            generation: runtime.generation, thumbnail: small, prepared: image)
        let controller = UIHostingController(rootView: ChatPhotoPreview(selection: selection).environment(runtime))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        func contains(_ view: UIView) -> Bool {
            if let rendered = view as? UIImageView, rendered.image === image { return true }
            return view.subviews.contains { contains($0) }
        }
        XCTAssertTrue(contains(controller.view), "First layout must contain the full decoded frame")
        try await Task.sleep(for: .milliseconds(80))
    }

    // Opt in only through scripts/verify_chat_oss.py. The loopback process owns
    // disposable Django identities. All object bodies travel directly to/from OSS.
    @MainActor func testLiveTransferAndScroll() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HK_CHAT_OSS_TEST"],
              let endpoint = URL(string: raw), endpoint.host == "127.0.0.1", endpoint.scheme == "http" else {
            throw XCTSkip("Requires isolated real OSS round-trip runner")
        }
        let transport = URLSession(configuration: .ephemeral)
        defer { transport.invalidateAndCancel() }
        let store = try ChatStore(directory: nil)
        let runtime = ChatRuntime(api: try client(), exchange: { _, path, _, body, _ in
            var request = URLRequest(url: endpoint.appending(path: path))
            request.httpMethod = "POST"
            request.httpBody = body ?? Data("{}".utf8)
            let (data, response) = try await transport.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ChatFailure.image }
            return data
        }, store: store)
        defer { runtime.stop() }
        struct Identity: Decodable { let id: String }
        let identity: Identity = try await runtime.api.get("room/")
        let path = "rooms/\(identity.id)/"
        for index in 0..<8 {
            let rect = CGRect(x: 0, y: 0, width: 1152, height: 2496)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(bounds: rect, format: format).jpegData(withCompressionQuality: 0.87) {
                UIColor(hue: CGFloat(index) / 8, saturation: 0.85, brightness: 0.9, alpha: 1).setFill()
                $0.fill(rect)
                UIColor.white.setFill()
                $0.fill(CGRect(x: 200, y: 500 + index * 75, width: 430, height: 140))
            }
            let parts = try await ChatMediaTransfer.describe([data], sources: ["album"], high: true)
            let part = try XCTUnwrap(parts.first)
            let grant: ChatMedia = try await runtime.api.post(path + "media/", body: part)
            let upload = try XCTUnwrap(grant.upload)
            do { try await ChatMediaTransfer.put(upload, media: part, bytes: data) { _ in } }
            catch { throw ChatFailure.upload }
            let packet = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "image",
                mediaIds: [grant.id], uploadGenerations: [try XCTUnwrap(grant.generation)],
                presenceSnapshot: ChatPresenceInput(identity: "unknown"), location: ChatLocationInput(state: "omitted"))
            let receipt: ChatReceipt = try await runtime.api.post(path + "messages/", body: packet)
            XCTAssertEqual(receipt.state, "published")
            print("CHAT_OSS uploaded=\(index + 1)")
        }
        let page: ChatHistory = try await runtime.api.get(path + "messages/")
        let room = ChatRoom(roomId: identity.id, title: "山路", type: "destination", state: "open", revision: 1,
            timezone: "Asia/Shanghai", capabilities: ["read"], visibilityRevision: page.visibilityRevision,
            serverTime: page.serverTime)
        runtime.activeRoom = room
        try await store.history(page, in: room)
        try await runtime.publish(room)
        let rows = runtime.messages
        XCTAssertEqual(rows.count, 8)
        XCTAssertTrue(rows.allSatisfy { !$0.mine && $0.media?.senderPreview == nil })
        XCTAssertEqual(runtime.thumbnailMetrics.count, 0)
        let photos = rows.compactMap(\.media)
        let first = try XCTUnwrap(photos.first)
        let requests = photos.map { photo in Task { try await runtime.thumbnail(photo, pixels: 640) } }
        for request in requests { _ = try await request.value }
        XCTAssertEqual(runtime.thumbnails.objectRequests, photos.count)
        XCTAssertEqual(runtime.thumbnailMetrics.count, photos.count)
        let large = try await runtime.viewerImage(first)
        XCTAssertEqual(large.cgImage?.height, 2496)
        XCTAssertEqual(runtime.thumbnails.objectRequests, photos.count + 1)
        let repeatOpen = try await runtime.viewerImage(first)
        XCTAssertTrue(large === repeatOpen)
        try await verifyFirstFrame(runtime, message: rows[0], image: repeatOpen)
        runtime.close()
        runtime.activeRoom = room
        try await runtime.publish(room)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(runtime.cachedThumbnail(first, pixels: 640))
        XCTAssertNil(runtime.cachedViewerImage(first))
        let restored = try await runtime.localViewerImage(first)
        XCTAssertEqual(restored?.cgImage?.height, 2496)
        let viewport = ChatTimelineViewport()
        let surface = ChatSurface(room: room, messages: rows, pending: [:], firstUnread: nil,
            highlighted: nil, header: nil, jump: 0, initial: nil, target: nil, previewing: false, runtime: runtime,
            viewport: viewport, configuration: { message, _ in
                UIHostingConfiguration {
                    if let message, let photo = message.media {
                        ChatImage(attachment: photo, hiddenInitially: false, message: message)
                            .id(message.liveKey).environment(runtime)
                    }
                }.margins(.all, 0)
            }, bottom: AnyView(Color.clear.frame(height: 64)), bottomChanged: { _ in }, saveAnchor: { _, _ in })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = ChatSurfaceController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.update(surface)
        controller.view.layoutIfNeeded()
        let list = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        func find(_ view: UIView) -> ChatPhotoView? {
            if let item = view as? ChatPhotoView { return item }
            for child in view.subviews { if let item = find(child) { return item } }
            return nil
        }
        // First sweep reads the persisted files. No test-only prewarming.
        for row in rows.indices {
            list.scrollToItem(at: IndexPath(item: row, section: 0), at: .centeredVertically, animated: false)
            list.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(list.contentSize.height, list.bounds.height)
        let before = runtime.thumbnailMetrics
        var checks = 0
        var matches = 0
        for step in 0..<160 {
            let progress = CGFloat(abs(step % 32 - 16)) / 16
            list.setContentOffset(CGPoint(x: 0, y: max(0, list.contentSize.height - list.bounds.height) * progress), animated: false)
            list.layoutIfNeeded()
            for cell in list.visibleCells where list.bounds.intersects(cell.frame) {
                guard let row = rows.first(where: { $0.liveKey == cell.accessibilityIdentifier }), let photo = row.media else { continue }
                checks += 1
                if let frame = find(cell)?.image, frame === runtime.cachedThumbnail(photo, pixels: 640) { matches += 1 }
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        print("CHAT_OSS steps=160 visible=\(matches)/\(checks) GET=\(runtime.thumbnails.objectRequests) bytes=\(runtime.thumbnails.receivedBytes) localHits=\(before.localHits) extraDecodes=\(runtime.thumbnailMetrics.decodes - before.decodes) fullHeight=\(large.cgImage?.height ?? 0)")
        XCTAssertGreaterThan(checks, 300)
        XCTAssertEqual(matches, checks)
        XCTAssertEqual(before.localHits, photos.count)
        XCTAssertEqual(runtime.thumbnailMetrics.decodes, before.decodes)
        XCTAssertEqual(runtime.thumbnails.objectRequests, photos.count + 1)
    }
}
