import XCTest
import UIKit
import SwiftUI
@testable import HikingApp

nonisolated final class ChatUploadOverlayTests: XCTestCase {
    @MainActor func testParallelUploadsAreByteWeightedAndNeverInventProgress() {
        let meter = ChatUploadMeter(bytes: [100, 300, 600])
        XCTAssertEqual(meter.display(nil), .transferring(0))
        meter.record(0.5, at: 1)
        meter.record(0.2, at: 0)
        meter.record(0.1, at: 1)
        meter.record(.nan, at: 2)
        meter.record(.infinity, at: 0)
        XCTAssertEqual(meter.display(0), .transferring(0.2))
        XCTAssertEqual(meter.display(1), .transferring(0.5))
        XCTAssertEqual(meter.display(nil), .transferring(0.17))
        meter.complete(1)
        meter.record(0.9, at: 1)
        XCTAssertEqual(meter.display(1), .hidden)
        XCTAssertEqual(meter.display(nil), .transferring(0.32))
        meter.record(2, at: 0)
        XCTAssertEqual(meter.display(0), .transferring(1))
        meter.complete(0)
        meter.complete(2)
        XCTAssertEqual(meter.display(nil), .hidden)
    }

    @MainActor func testRetryButtonAndReuse() throws {
        let view = ChatUploadOverlay()
        view.frame = CGRect(x: 0, y: 0, width: 92, height: 200)
        view.layoutIfNeeded()
        var retries = 0
        view.configure(key: "a", state: .transferring(0.3)) { XCTFail() }
        let center = CGPoint(x: 46, y: 100)
        XCTAssertFalse(view.point(inside: center, with: nil))
        XCTAssertEqual(view.arc.strokeEnd, 0.3, accuracy: 0.001)
        view.configure(key: "a", state: .failed) { retries += 1 }
        XCTAssertTrue(view.point(inside: center, with: nil))
        XCTAssertFalse(view.point(inside: CGPoint(x: 5, y: 5), with: nil))
        let button = try XCTUnwrap(view.hitTest(center, with: nil) as? UIButton)
        button.sendActions(for: .touchUpInside)
        view.configure(key: "b", state: .offline) { XCTFail() }
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
        XCTAssertFalse(view.point(inside: center, with: nil))
        view.configure(key: "b", state: .hidden) { XCTFail() }
        XCTAssertEqual(view.alpha, 0)
        XCTAssertNil(view.arc.animation(forKey: "upload"))
    }

    @MainActor private func room(_ type: String) -> ChatRoom {
        var room = ChatRoom(roomId: type, title: "测试", type: type, state: "open", revision: 1,
                            timezone: "Asia/Shanghai", capabilities: ["read","send","image"],
                            visibilityRevision: 1, serverTime: Date().ISO8601Format())
        if type == "team" { room.team = .init(planId: "p", membershipEpoch: 1, members: []) }
        if type == "direct" {
            room.peer = .init(contactId: "c", author: .init(id: "p", name: "徒友"), isMutual: false,
                              hasDialogue: true, chatMode: "replied", reserved: 0, canSend: true,
                              foldMedia: false, relationRevision: 1)
        }
        return room
    }

    @MainActor private func runtime(_ room: ChatRoom) async throws -> ChatRuntime {
        let store = try ChatStore(directory: nil)
        try await store.history(.init(items: [], watermark: "0", visibilityRevision: 1, serverTime: room.serverTime), in: room)
        let url = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: UUID().uuidString)
        let runtime = ChatRuntime(api: DestinationAPI(baseURL: url, accountID: 1, tokens: auth), exchange: { _,_,_,_,_ in
            XCTFail("No network during selection or offline staging")
            throw ChatFailure.permission
        }, store: store)
        runtime.activeRoom = room
        return runtime
    }

    @MainActor private func picker(_ room: ChatRoom, count: Int) throws -> ChatAlbumController {
        let picker = ChatAlbumController(config: ChatAlbumPicker(roomType: room.type, limit: 9, caption: "测试",
            categories: ["相册"], onSend: { _,_,_,_,_ in XCTFail() }, onCancel: {}, roomID: room.id))
        for i in 0..<count {
            let size = CGSize(width: 80 + i, height: 110)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                UIColor.systemGreen.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            try picker.session.append([ChatAlbumItem(capture: image)])
        }
        return picker
    }

    @MainActor func testImmediateEchoAndOutboxHaveSameIdentityInAllRooms() async throws {
        for type in ["direct", "destination", "team"] {
            for count in [1, 2, 3, 4, 9] {
                let room = room(type)
                let runtime = try await runtime(room)
                defer { runtime.stop() }
                runtime.imageOffline = true
                let picker = try picker(room, count: count)
                picker.session.grouped = count != 9
                let preparation = ChatAlbumPreparation()
                let id = UUID().uuidString.lowercased()
                let command = ChatSend(clientMessageId: id, kind: "image", body: "测试")
                let epoch = runtime.generation
                XCTAssertTrue(preparation.start(picker, room: room, epoch: epoch, runtime: runtime, metadata: command,
                    validate: { true }) { bytes, _, original, grouped, sources in
                    try await runtime.submitAlbum(bytes, sources: sources, highQuality: original, grouped: grouped,
                                                  metadata: command, room: room, originalDraft: "", epoch: epoch)
                })
                let echo = try XCTUnwrap(runtime.transcript.first)
                XCTAssertEqual(echo.attachments?.count, count)
                XCTAssertEqual(runtime.imagePreviews.count, count)
                XCTAssertTrue(runtime.messages.isEmpty)
                XCTAssertEqual(runtime.photoUploadDisplay(echo, client: id, ordinal: nil), .offline)
                picker.stop()
                await preparation.task?.value
                XCTAssertNil(preparation.failure)
                XCTAssertEqual(runtime.transcript.map(\.liveKey), [echo.liveKey])
                XCTAssertEqual(runtime.messages.first?.presentation, echo.presentation)
                XCTAssertEqual(runtime.imagePreviews.count, count)
                XCTAssertEqual(runtime.pending[id], "sending")
                let jobs = try await runtime.store().jobs()
                XCTAssertEqual(jobs.map(\.id), [id])
            }
        }
    }

    @MainActor func testPreparationCancellationRemovesEchoAndRetainsDraft() async throws {
        let room = room("team")
        let runtime = try await runtime(room)
        defer { runtime.stop() }
        let picker = try picker(room, count: 2)
        let preparation = ChatAlbumPreparation()
        let command = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "image")
        let epoch = runtime.generation
        XCTAssertTrue(preparation.start(picker, room: room, epoch: epoch, runtime: runtime,
            metadata: command, validate: { true }) { _,_,_,_,_ in XCTFail() })
        runtime.cancelPreparation[command.clientMessageId]?()
        await preparation.task?.value
        XCTAssertTrue(runtime.transcript.isEmpty)
        XCTAssertTrue(runtime.imagePreviews.isEmpty)
        XCTAssertNotNil(preparation.failure)
        let jobs = try await runtime.store().jobs()
        XCTAssertTrue(jobs.isEmpty)
    }
}

extension ChatUploadOverlayTests {
    @MainActor func testUIKitTracksLiveBytesWithoutResizingAndFadesOnSuccess() async throws {
        let room = room("direct")
        let runtime = try await runtime(room)
        defer { runtime.stop() }
        let client = UUID().uuidString.lowercased()
        let thumb = try XCTUnwrap(UIImage(systemName: "photo"))
        let part = ChatAttachment(id: "temp", source: "album", width: 1206, height: 2622, ordinal: 0)
        let row = ChatMessage(id: client, roomId: room.id, version: 0, publishSeq: "0", mine: true,
            clientMessageId: client, kind: "image", schemaVersion: 1, attachments: [part],
            submittedAt: room.serverTime, publishedAt: room.serverTime, expiresAt: Date.distantFuture.ISO8601Format())
        runtime.stagePhotos(row, previews: [thumb])
        let meter = ChatUploadMeter(bytes: [100])
        runtime.uploadMeters[client] = meter
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = try XCTUnwrap(scene.windows.first { !$0.isHidden && $0.windowLevel == .normal }?.rootViewController)
        let host = UIHostingController(rootView: ChatImage(attachment: part, hiddenInitially: false, message: row).environment(runtime))
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        defer { host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent() }
        host.view.layoutIfNeeded()
        func overlay(_ view: UIView) -> ChatUploadOverlay? {
            if let mask = view as? ChatUploadOverlay { return mask }
            for child in view.subviews { if let found = overlay(child) { return found } }
            return nil
        }
        let mask = try XCTUnwrap(overlay(host.view))
        let rect = mask.convert(mask.bounds, to: host.view)
        XCTAssertEqual(rect.size, CGSize(width: 92, height: 200))
        XCTAssertEqual(mask.display, .transferring(0))
        meter.record(0.45, at: 0)
        for _ in 0..<80 where mask.display != .transferring(0.45) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(mask.display, .transferring(0.45))
        XCTAssertEqual(mask.arc.strokeEnd, 0.45, accuracy: 0.001)
        XCTAssertEqual(mask.alpha, 1)
        meter.complete(0)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(mask.display, .hidden)
        XCTAssertEqual(mask.alpha, 0)
        XCTAssertEqual(mask.convert(mask.bounds, to: host.view), rect)
    }
}
