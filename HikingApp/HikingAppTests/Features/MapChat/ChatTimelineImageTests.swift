import SwiftUI
import UIKit
import XCTest
@testable import HikingApp

/// ImageRenderer omits native subviews. Snapshot the actual UIKit layer synchronously,
/// before giving a network, disk or decoding task a chance to populate the image.
@MainActor func chatFirstFrame(_ content: some View, side: CGFloat) throws -> CGImage {
    let size = CGSize(width: side, height: side)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let parent = try XCTUnwrap(scene.windows.first { !$0.isHidden && $0.windowLevel == .normal }?.rootViewController)
    let host = UIHostingController(rootView: content)
    host.safeAreaRegions = []
    parent.addChild(host)
    host.view.frame = parent.view.bounds
    parent.view.addSubview(host.view)
    host.didMove(toParent: parent)
    defer {
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
    }
    host.view.layoutIfNeeded()
    let photo = try XCTUnwrap(findPhoto(host.view))
    XCTAssertNotNil(photo.image)
    XCTAssertEqual(photo.bounds.width, side, accuracy: 1)
    XCTAssertEqual(photo.bounds.height, side, accuracy: 1)
    let rect = photo.convert(photo.bounds, to: host.view)
    XCTAssertTrue(host.view.bounds.contains(rect))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let frame = UIGraphicsImageRenderer(size: size, format: format).image { context in
        context.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
        host.view.layer.render(in: context.cgContext)
    }
    return try XCTUnwrap(frame.cgImage)
}

@MainActor private func findPhoto(_ view: UIView) -> ChatPhotoView? {
    if let photo = view as? ChatPhotoView { return photo }
    for child in view.subviews { if let result = findPhoto(child) { return result } }
    return nil
}

nonisolated final class ChatTimelineImageTests: XCTestCase {
    @MainActor func testGeometryMatchesReferenceAndKeepsPreviewTappable() {
        XCTAssertEqual(ChatPhotoLayout.size(width: 1206, height: 2622), CGSize(width: 92, height: 200))
        XCTAssertEqual(ChatPhotoLayout.size(width: 2622, height: 1206), CGSize(width: 200, height: 92))
        XCTAssertEqual(ChatPhotoLayout.size(width: 4032, height: 3024), CGSize(width: 200, height: 150))
        XCTAssertEqual(ChatPhotoLayout.size(width: 1, height: 1), CGSize(width: 156, height: 156))
        XCTAssertEqual(ChatPhotoLayout.size(width: 1, height: 100), CGSize(width: 80, height: 200))
        XCTAssertEqual(ChatPhotoLayout.size(width: 0, height: 0), CGSize(width: 156, height: 156))
    }

    @MainActor func testScrollStopReversalLongPressAndTap() {
        for index in 0..<500 {
            var track = ChatPhotoTouch(start: .zero, time: 0, scrolling: false)
            let dy = CGFloat(8 + index % 120) * (index.isMultiple(of: 2) ? -1 : 1)
            let point = CGPoint(x: dy / 3, y: dy)
            track.track(point, at: 0.02, scrolling: false)
            track.track(.zero, at: 0.04, scrolling: false)
            XCTAssertFalse(track.eligible)
            XCTAssertFalse(ChatReplyPan.accepts(point, startX: 170))
        }
        var tap = ChatPhotoTouch(start: .zero, time: 0, scrolling: false)
        tap.track(CGPoint(x: 3, y: -2), at: 0.12, scrolling: false)
        XCTAssertTrue(tap.eligible)
        tap.track(.zero, at: 0.5, scrolling: false)
        XCTAssertFalse(tap.eligible)
        var stop = ChatPhotoTouch(start: .zero, time: 0, scrolling: true)
        stop.track(.zero, at: 0.04, scrolling: false)
        XCTAssertFalse(stop.eligible)
        var moving = ChatPhotoTouch(start: .zero, time: 0, scrolling: false)
        moving.track(.zero, at: 0.02, scrolling: true)
        XCTAssertFalse(moving.eligible)
        XCTAssertTrue(ChatReplyPan.accepts(CGPoint(x: -120, y: 5), startX: 72))
        XCTAssertFalse(ChatReplyPan.accepts(CGPoint(x: -120, y: 5), startX: 14))
        XCTAssertFalse(ChatReplyPan.accepts(CGPoint(x: 120, y: 5), startX: 72))
    }

    @MainActor func testReuseNeverOpensPreviousPhoto() throws {
        let view = ChatPhotoView()
        let frame = try XCTUnwrap(UIImage(systemName: "photo"))
        var opened: [Int] = []
        view.bind(frame, identity: "a") { _ in opened.append(1) }
        view.bind(frame, identity: "b") { source in
            XCTAssertTrue(source === view)
            opened.append(2)
        }
        XCTAssertTrue(view.accessibilityActivate())
        XCTAssertEqual(view.gestureRecognizers?.count, 1)
        view.bind(nil, identity: "", action: nil)
        XCTAssertNil(view.image)
        XCTAssertFalse(view.accessibilityActivate())
        XCTAssertEqual(opened, [2])
    }

    #if DEBUG
    @MainActor func testRapidScrollAndWarmReentry() async throws {
        let (runtime, room, rows) = try await ChatPhotoFixture.make()
        defer { runtime.stop() }
        let older = ChatThumbnailPrefetch.candidates(in: rows, visible: 10...14, room: room.id, direction: -1)
        let newer = ChatThumbnailPrefetch.candidates(in: rows, visible: 10...14, room: room.id, direction: 1)
        XCTAssertEqual(older.first?.id, "i10")
        XCTAssertEqual(newer.first?.id, "i16")
        XCTAssertEqual(older.count, 10)
        XCTAssertEqual(newer.count, 10)
        XCTAssertEqual(runtime.messages.count, 24)
        let viewport = ChatTimelineViewport()
        let session = ConversationSession()
        let surface = ChatSurface(room: room, messages: runtime.messages, pending: [:], firstUnread: nil,
            highlighted: nil, header: nil, jump: 0, initial: nil, target: nil, previewing: false, runtime: runtime,
            viewport: viewport, configuration: { message, _ in
                UIHostingConfiguration {
                    if let message {
                        ChatBubble(room: room, message: message, grouped: false, inspect: { _ in }, reply: { _ in },
                                   report: { _ in }, context: { _ in })
                            .id(message.liveKey).padding(6)
                            .environment(runtime).environment(\.chatImageSession, session)
                            .environment(\.captureChatImagePosition, ChatPreviewCapture(viewport: viewport))
                    }
                }.margins(.all, 0)
            }, bottom: AnyView(Color.clear.frame(height: 60)), bottomChanged: { _ in }, saveAnchor: { _,_ in })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = ChatSurfaceController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.update(surface)
        controller.view.layoutIfNeeded()
        let list = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        try await Task.sleep(for: .milliseconds(150))
        for row in rows { await runtime.warmThumbnail(try XCTUnwrap(row.media), pixels: 640) }
        let before = runtime.thumbnailMetrics
        XCTAssertEqual(before.decodes, 24)
        XCTAssertEqual(before.count, 24)
        print("CHAT_GEOMETRY viewport=\(list.bounds) content=\(list.contentSize) first=\(list.visibleCells.first?.frame ?? .zero)")
        XCTAssertGreaterThan(list.contentSize.height, 3000)
        var checks = 0
        var hits = 0
        for step in 0..<120 {
            let progress = CGFloat(abs(step % 40 - 20)) / 20
            list.setContentOffset(CGPoint(x: 0, y: max(0, list.contentSize.height - list.bounds.height) * progress), animated: false)
            list.layoutIfNeeded()
            for cell in list.visibleCells where list.bounds.intersects(cell.frame) {
                guard let key = cell.accessibilityIdentifier, let row = rows.first(where: { $0.liveKey == key }),
                      let media = row.media else { continue }
                checks += 1
                if let photo = findPhoto(cell), let frame = photo.image,
                   frame === runtime.cachedThumbnail(media, pixels: 640) { hits += 1 }
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        XCTAssertGreaterThan(checks, 300)
        XCTAssertEqual(hits, checks)
        XCTAssertFalse(session.viewingImage)
        XCTAssertEqual(runtime.thumbnailMetrics.decodes, before.decodes)
        XCTAssertEqual(runtime.thumbnails.batchRequests, 0)
        XCTAssertEqual(runtime.thumbnails.objectRequests, 0)
        print("CHAT_IMAGE_QA steps=120 matched=\(hits)/\(checks) decodes=\(before.decodes) warmHits=\(runtime.thumbnailMetrics.warmHits) requests=\(runtime.thumbnails.objectRequests)")
    }
    #endif
}
