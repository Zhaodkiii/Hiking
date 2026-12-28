import UIKit
import SwiftUI
import XCTest
import ImageIO
@testable import HikingApp

nonisolated final class ChatAlbumTests: XCTestCase {
    @MainActor private func picture(_ width: CGFloat = 48, _ height: CGFloat = 64) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    @MainActor func testScreenshotGridAndPanoramaWidths() {
        for width: CGFloat in [320, 375, 392, 402, 430, 620] {
            let items = (0..<8).map { ChatAlbumGrid.frame(item: $0, width: width, scale: 3) }
            XCTAssertEqual(items[0].origin, .zero)
            XCTAssertEqual(items[0].height, items[1].height * 2 + 1)
            XCTAssertEqual(items[1].minX, items[0].maxX + 1)
            XCTAssertEqual(items[3].minX, items[1].minX)
            XCTAssertEqual(items[2].maxX, width, accuracy: 0.01)
            XCTAssertEqual(items[4].maxX, width, accuracy: 0.01)
            XCTAssertEqual(items[5].minX, 0)
            XCTAssertEqual(items[5].minY, items[0].maxY + 1, accuracy: 0.01)
            XCTAssertEqual(items[7].maxX, width, accuracy: 0.01)
            for (i, item) in items.enumerated() {
                for other in items.dropFirst(i + 1) { XCTAssertFalse(other.intersects(item)) }
            }
        }
    }

    @MainActor func testAtomicSelectionReorderAndDeduplication() throws {
        let session = ChatAlbumSession(limit: 3, caption: "草稿")
        let a = ChatAlbumItem(capture: picture())
        let b = ChatAlbumItem(capture: picture())
        let c = ChatAlbumItem(capture: picture())
        try session.append([a])
        XCTAssertThrowsError(try session.append([b, a]))
        XCTAssertThrowsError(try session.append([b, b]))
        XCTAssertEqual(session.selected.map(\.id), [a.id])
        session.excluded.insert(b.id)
        XCTAssertThrowsError(try session.append([b]))
        session.excluded.removeAll()
        try session.append([b, c])
        session.move(from: 2, to: 0)
        XCTAssertEqual(session.selected.map(\.id), [c.id, a.id, b.id])
        session.selected.remove(at: 1)
        try session.append([a])
        XCTAssertEqual(session.selected.map(\.id), [c.id, b.id, a.id])
        XCTAssertEqual(session.caption, "草稿")
    }

    @MainActor func testRestrictedAndNormalBudgetNeverTruncate() throws {
        for limit in [0, 1, 9, 100] {
            let session = ChatAlbumSession(limit: limit, caption: "")
            let count = min(limit, 9)
            let items = (0...count).map { _ in ChatAlbumItem(capture: picture()) }
            XCTAssertThrowsError(try session.append(items))
            XCTAssertTrue(session.selected.isEmpty)
            try session.append(Array(items.dropLast()))
            XCTAssertThrowsError(try session.append([items[count]]))
            XCTAssertEqual(session.selected.count, count)
        }
    }

    @MainActor func testEncodedDimensionsAndMetadata() async throws {
        let image = picture(3000, 900)
        for original in [true, false] {
            let data = try await ChatAlbumMedia.encode(image, original: original)
            XCTAssertFalse(data.isEmpty)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), 1)
            let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            XCTAssertNil(metadata[kCGImagePropertyGPSDictionary])
            XCTAssertEqual(metadata[kCGImagePropertyPixelWidth] as? Int, original ? 3000 : 2048)
        }
        let large = 32 * 1024 * 1024
        let grant = ChatUpload(method: "PUT", url: "https://bucket.oss-cn-hangzhou.aliyuncs.com/media",
            headers: ["Content-Type":"image/jpeg", "x-oss-object-acl":"private", "x-oss-forbid-overwrite":"true"],
            expiresAt: Date().addingTimeInterval(120).ISO8601Format(), maxBytes: large)
        XCTAssertNoThrow(try ChatMediaTransfer.request(grant, count: large))
    }

    @MainActor func testRevokedOrInvalidAssetNeverFallsBack() async {
        var revoked = ChatAlbumItem(capture: picture())
        revoked.unavailable = true
        revoked.edited = true
        do {
            _ = try await ChatAlbumMedia.image(revoked, edge: 2048, progress: { _ in })
            XCTFail("revoked asset exported")
        } catch { XCTAssertTrue(error is ChatAlbumFailure) }
        do {
            _ = try await ChatAlbumMedia.decode(Data("invalid".utf8), edge: 2048, acceptStill: true)
            XCTFail("invalid data decoded")
        } catch { XCTAssertTrue(error is ChatAlbumFailure) }
    }

    @MainActor func testSnapshotHoldsReferencesAndRestoresSelectionOrder() throws {
        let a = ChatAlbumSnapshot.Item(id: "a", fromLibrary: true, edited: true, acceptsStill: false, file: UUID())
        let b = ChatAlbumSnapshot.Item(id: "b", fromLibrary: false, edited: false, acceptsStill: false, file: UUID())
        let snapshot = ChatAlbumSnapshot(items: [b, a],
            caption: "明天出发", baseCaption: "集合", original: true, grouped: false, album: "A",
            offset: 240, expanded: true)
        let bytes = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(ChatAlbumSnapshot.self, from: bytes)
        XCTAssertEqual(restored.items.map(\.id), ["b", "a"])
        XCTAssertEqual(restored.caption, "明天出发")
        XCTAssertEqual(restored.offset, 240)
        XCTAssertTrue(restored.original && !restored.grouped && restored.expanded)
        XCTAssertTrue(ChatAlbumItem(restoring: a, asset: nil, rendered: picture()).unavailable)
        XCTAssertTrue(ChatAlbumItem(restoring: b, asset: nil, rendered: nil).unavailable)
        XCTAssertFalse(ChatAlbumItem(restoring: b, asset: nil, rendered: picture()).unavailable)
    }

    @MainActor func testSnapshotFileRestoresProcessedImageAndCanBeDiscarded() async throws {
        let id = UUID()
        let root = URL.temporaryDirectory.appending(path: id.uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try await ChatAlbumMedia.encode(picture(144, 128), original: true)
        try await ChatAlbumSnapshot.write(data, root: root, id: id)
        XCTAssertEqual(try Data(contentsOf: root.appending(path: id.uuidString)), data)
        let result = try await ChatAlbumSnapshot.read(id, root: root)
        XCTAssertEqual(result.size.width, 144)
        XCTAssertEqual(result.size.height, 128)
        await ChatAlbumSnapshot.remove([id], root: root)
        let discarded = try? await ChatAlbumSnapshot.read(id, root: root)
        XCTAssertNil(discarded)
    }
}

// Deterministic pan samples feed the production UIKit target without requiring
// XCTest coordinate timing, real camera hardware or photo library permission.
@MainActor
private final class AlbumTestPan: UIPanGestureRecognizer {
    var phase: UIGestureRecognizer.State = .possible
    var movement: CGFloat = 0
    var speed = CGPoint(x: 0, y: -725)
    var point = CGPoint(x: 180, y: 28)
    override var state: UIGestureRecognizer.State {
        get { phase }
        set { phase = newValue }
    }
    override func translation(in view: UIView?) -> CGPoint { CGPoint(x: 0, y: movement) }
    override func velocity(in view: UIView?) -> CGPoint { speed }
    override func location(in view: UIView?) -> CGPoint { point }
}

extension ChatAlbumTests {
    @MainActor private func controller(limit: Int = 9,
                                       send: @escaping ([Data], String, Bool, Bool, [String]) async throws -> Void = { _,_,_,_,_ in XCTFail("未经确认就发送") }) -> ChatAlbumController {
        let picker = ChatAlbumPicker(roomType: limit == 1 ? "direct" : "team",
                                     limit: limit, caption: "明天见",
                                     categories: ["位置", "路线", "行程", "集合点", "装备清单", "重要通知"],
                                     onSend: send,
                                     onCancel: {}, roomTitle: "武功山两日徒步")
        let controller = ChatAlbumController(config: picker)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return controller
    }

    @MainActor func testUIKitDetentsShareGridAndChoosePanOwner() throws {
        let album = controller()
        defer { album.stop() }
        let originalGrid = album.grid
        let originalCamera = album.camera
        XCTAssertTrue(album.panel.gestureRecognizers?.contains { $0 is UIPanGestureRecognizer && $0.delegate === album } == true)
        XCTAssertEqual(album.panel.frame.minY, 291, accuracy: 1)
        XCTAssertEqual(album.panel.frame.minX, 5)
        XCTAssertFalse(album.month.isUserInteractionEnabled)
        let pan = AlbumTestPan()
        let target = NSSelectorFromString("movePanel:")
        XCTAssertTrue(album.responds(to: target))
        func sample(_ phase: UIGestureRecognizer.State, _ travel: CGFloat) {
            pan.phase = phase
            pan.movement = travel
            UIView.performWithoutAnimation {
                XCTAssertTrue(UIApplication.shared.sendAction(target, to: album, from: pan, for: nil))
                album.view.layoutIfNeeded()
            }
        }
        pan.speed = CGPoint(x: 140, y: -40)
        XCTAssertFalse(album.gestureRecognizerShouldBegin(pan))
        pan.speed = CGPoint(x: 0, y: -700)
        pan.point = album.bar.center
        XCTAssertFalse(album.gestureRecognizerShouldBegin(pan))
        pan.point = CGPoint(x: 180, y: 28)
        XCTAssertTrue(album.gestureRecognizerShouldBegin(pan))
        let frameA = album.panel.frame
        let barA = album.bar.convert(album.bar.bounds, to: album.view)
        sample(.began, 0)
        sample(.changed, -100)
        XCTAssertLessThan(album.panel.frame.minY, frameA.minY)
        sample(.cancelled, -100)
        XCTAssertEqual(album.panel.frame, frameA)
        sample(.began, 0)
        sample(.changed, -205)
        sample(.ended, -205)
        XCTAssertTrue(album.expanded)
        XCTAssertEqual(album.panel.frame.minX, 0)
        XCTAssertEqual(album.panel.frame.width, 402)
        let barB = album.bar.convert(album.bar.bounds, to: album.view)
        XCTAssertEqual(barB.minY, barA.minY, accuracy: 1)
        XCTAssertEqual(barB.minX, 22, accuracy: 1)
        XCTAssertTrue(album.grid === originalGrid)
        XCTAssertTrue(album.camera === originalCamera)
        pan.speed = CGPoint(x: 0, y: 760)
        XCTAssertTrue(album.gestureRecognizerShouldBegin(pan))
        sample(.began, 0)
        sample(.changed, 170)
        sample(.ended, 170)
        XCTAssertFalse(album.expanded)
        XCTAssertEqual(album.panel.frame, frameA)
        XCTAssertTrue(album.grid === originalGrid)
    }

    @MainActor func testUIKitAlbumSelectionToolbarAndSingleCommit() async throws {
        var calls = 0
        let album = controller { files, caption, original, grouped, source in
            calls += 1
            XCTAssertEqual(caption, "明天见")
            XCTAssertFalse(grouped)
            XCTAssertTrue(original)
            XCTAssertEqual(source, ["camera", "camera"])
            XCTAssertEqual(files.compactMap { UIImage(data: $0)?.size.width }, [106, 64])
        }
        defer { album.stop() }
        XCTAssertFalse(album.categories.isHidden)
        XCTAssertTrue(album.actions.isHidden)
        XCTAssertGreaterThan(album.categories.contentSize.width, album.bar.bounds.width)
        try album.session.append([ChatAlbumItem(capture: picture(64))])
        album.refreshSelection()
        XCTAssertTrue(album.categories.isHidden)
        XCTAssertFalse(album.actions.isHidden)
        XCTAssertTrue(album.merge.isHidden)
        XCTAssertEqual(album.recipient.accessibilityLabel, (L10n.usesChinese ? "发送给 武功山两日徒步" : "Send to 武功山两日徒步"))
        try album.session.append([ChatAlbumItem(capture: picture(106))])
        album.session.move(from: 1, to: 0)
        album.refreshSelection()
        XCTAssertFalse(album.merge.isHidden)
        album.merge.sendActions(for: .touchUpInside)
        XCTAssertFalse(album.session.grouped)
        let quality = try XCTUnwrap(album.actions.arrangedSubviews[1] as? UIButton)
        quality.sendActions(for: .touchUpInside)
        XCTAssertTrue(album.session.original)
        let submit = try XCTUnwrap(album.actions.arrangedSubviews.last as? UIButton)
        XCTAssertEqual(submit.configuration?.title, (L10n.usesChinese ? "发送(2)" : "Send(2)"))
        XCTAssertTrue(submit.isEnabled)
        XCTAssertEqual(calls, 0)
        submit.sendActions(for: .touchUpInside)
        submit.sendActions(for: .touchUpInside)
        await album.export?.value
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testUIKitRevokedPlaceholderAndStrangerLimitBlockSubmit() throws {
        let album = controller(limit: 1)
        defer { album.stop() }
        let removed = ChatAlbumSnapshot.Item(id: "removed", fromLibrary: true,
                                               edited: true, acceptsStill: false, file: UUID())
        try album.session.append([ChatAlbumItem(restoring: removed, asset: nil, rendered: nil)])
        album.refreshSelection()
        XCTAssertThrowsError(try album.session.append([ChatAlbumItem(capture: picture())]))
        XCTAssertFalse(try XCTUnwrap(album.actions.arrangedSubviews.last as? UIButton).isEnabled)
        album.commit()
        XCTAssertNil(album.export)
        album.session.selected.removeAll()
        album.refreshSelection()
        XCTAssertFalse(album.categories.isHidden)
        XCTAssertTrue(album.recipient.isHidden)
        XCTAssertTrue(album.actions.isHidden)
    }
}

extension ChatAlbumTests {
    @MainActor func testUIKitCameraAppendHasSeparateBudgetAndOnlyReturnsToCamera() async throws {
        let parent = controller()
        let append = controller(limit: 1)
        defer { parent.stop(); append.stop() }
        try parent.session.append((0..<7).map { _ in ChatAlbumItem(capture: picture()) })
        let originalOrder = parent.session.selected.map(\.id)
        let pendingCameraCount = 1
        XCTAssertEqual(parent.session.limit - originalOrder.count - pendingCameraCount, append.session.limit)
        append.session.excluded = Set(originalOrder)
        var returned: [Int] = []
        append.returningToCamera = { returned.append($0.count) }
        XCTAssertThrowsError(try append.session.append([parent.session.selected[0]]))
        try append.session.append([ChatAlbumItem(capture: picture())])
        XCTAssertThrowsError(try append.session.append([ChatAlbumItem(capture: picture())]))
        append.refreshSelection()
        let add = try XCTUnwrap(append.actions.arrangedSubviews.last as? UIButton)
        XCTAssertEqual(add.configuration?.title, (L10n.usesChinese ? "添加(1)" : "Add(1)"))
        XCTAssertTrue(append.merge.isHidden)
        XCTAssertTrue(append.recipient.isHidden)
        add.sendActions(for: .touchUpInside)
        await append.export?.value
        XCTAssertEqual(returned, [1])
        XCTAssertEqual(parent.session.selected.map(\.id), originalOrder)
        XCTAssertNil(parent.export)
    }
}

extension ChatAlbumTests {
    @MainActor func testCategorySwitchKeepsResourceStateButReleasesMap() throws {
        let sheet = controller()
        defer { sheet.stop() }
        sheet.config.page = { AnyView(Text($0)) }
        let grid = sheet.grid
        let session = sheet.session
        sheet.chooseCategory("路线")
        let first = try XCTUnwrap(sheet.tabs.active)
        sheet.tabs.queries["路线"]?.text = "山"
        sheet.chooseCategory("位置")
        let map = try XCTUnwrap(sheet.tabs.active)
        XCTAssertNil(first.parent)
        sheet.chooseCategory("路线")
        XCTAssertNil(map.parent)
        XCTAssertNil(sheet.tabs.retained["位置"])
        XCTAssertTrue(sheet.tabs.active === first)
        XCTAssertEqual(sheet.tabs.search.text, "山")
        XCTAssertFalse(sheet.tabs.search.isHidden)
        sheet.chooseCategory("未知分类")
        XCTAssertEqual(sheet.tabs.current, "路线")
        for _ in 0..<12 {
            sheet.chooseCategory("行程")
            sheet.chooseCategory("相册")
            sheet.chooseCategory("路线")
            XCTAssertEqual(sheet.children.count, 1)
        }
        sheet.chooseCategory("相册")
        XCTAssertTrue(sheet.children.isEmpty)
        XCTAssertTrue(sheet.grid === grid)
        XCTAssertTrue(sheet.session === session)
        XCTAssertFalse(grid.isHidden)
        XCTAssertFalse(sheet.bar.isHidden)
        XCTAssertEqual(sheet.backdrop.bounds, sheet.view.bounds)
        XCTAssertEqual(sheet.backgroundMaterial.frame, sheet.view.bounds)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertTrue(sheet.tabs.retained.isEmpty)
        sheet.chooseCategory("路线")
        XCTAssertFalse(sheet.tabs.active === first)
        XCTAssertEqual(sheet.tabs.search.text, "山")
        XCTAssertTrue(sheet.grid === grid)
    }

    @MainActor func testAttachmentErrorsHideServerInternals() {
        let failures: [Error] = [DestinationAPIError.http(502, "gateway"),
                                 URLError(.notConnectedToInternet), URLError(.timedOut),
                                 DestinationAPIError.http(403, "LOCATION_DENIED")]
        for error in failures {
            let message = ChatAttachmentError.message(error)
            XCTAssertFalse(message.isEmpty)
            for internalText in ["502", "-1009", "gateway", "NSURLErrorDomain", "LOCATION_DENIED"] {
                XCTAssertFalse(message.contains(internalText))
            }
        }
    }
}

extension ChatAlbumTests {
    @MainActor func testHandedOffSelectionSurvivesDismissalAndCommitsOnce() async throws {
        let picker = controller()
        let preparation = ChatAlbumPreparation()
        let epoch = UUID()
        let room = ChatRoom(roomId: "place", title: "测试", type: "destination", state: "open", revision: 2,
                            timezone: "Asia/Shanghai", capabilities: ["send","image"], visibilityRevision: 5,
                            serverTime: Date().ISO8601Format(), destinationId: "public", boundaryRevision: 8)
        picker.config.roomID = room.id
        try picker.session.append([ChatAlbumItem(capture: picture(56)), ChatAlbumItem(capture: picture(88))])
        var calls = 0
        picker.config.handoff = { album in
            XCTAssertTrue(preparation.start(album, room: room, epoch: epoch, validate: { true }) {
                files, caption, _, _, sources in
                XCTAssertEqual(sources, ["camera","camera"])
                XCTAssertEqual(files.compactMap { UIImage(data: $0)?.size.width }, [56,88])
                XCTAssertEqual(caption, "明天见")
                calls += 1
            })
        }
        picker.commit()
        picker.commit()
        XCTAssertNil(picker.export)
        XCTAssertTrue(picker.handedOff)
        picker.session.caption = "第二条文字"
        picker.stop()
        await preparation.task?.value
        XCTAssertEqual(calls, 1)
        XCTAssertNil(preparation.failure)
    }

    @MainActor func testFailedAlbumIsRecoverableOnlyBySameRoomAndEpoch() async throws {
        let picker = controller()
        let preparation = ChatAlbumPreparation()
        let epoch = UUID()
        let room = ChatRoom(roomId: "place", title: "测试", type: "destination", state: "open", revision: 2,
                            timezone: "Asia/Shanghai", capabilities: ["send","image"], visibilityRevision: 5,
                            serverTime: Date().ISO8601Format(), destinationId: "public", boundaryRevision: 8)
        picker.config.roomID = room.id
        try picker.session.append([ChatAlbumItem(capture: picture())])
        XCTAssertTrue(preparation.start(picker, room: room, epoch: epoch, validate: { true }) {
            _,_,_,_,_ in throw ChatFailure.storage
        })
        picker.stop()
        await preparation.task?.value
        XCTAssertNotNil(preparation.failure)
        let replacement = controller()
        replacement.config.roomID = room.id
        defer { replacement.stop() }
        XCTAssertFalse(preparation.restore(replacement, room: room, epoch: UUID()))
        XCTAssertTrue(preparation.restore(replacement, room: room, epoch: epoch))
        XCTAssertEqual(replacement.session.selected.map(\.id), picker.session.selected.map(\.id))
        XCTAssertNotNil(replacement.session.selected.first?.rendered)
        XCTAssertNil(preparation.failure)
    }
}
